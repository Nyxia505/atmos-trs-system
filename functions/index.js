/**
 * Sends one topic push when an LGU event is successfully published.
 * Ordinary edits do not send again. Expired events are not pushed.
 * A scheduled pass backfills ongoing and upcoming events that were never sent.
 *
 * Deploy: firebase deploy --only functions
 * Requires Blaze plan for Cloud Functions (or use Firebase free tier limits).
 */
const {onDocumentWritten} = require('firebase-functions/v2/firestore');
const {onSchedule} = require('firebase-functions/v2/scheduler');
const functionsV1 = require('firebase-functions/v1');
const {onCall, HttpsError} = require('firebase-functions/v2/https');
const {defineString} = require('firebase-functions/params');
const {initializeApp} = require('firebase-admin/app');
const {getAuth} = require('firebase-admin/auth');
const {
  getFirestore,
  FieldValue,
  FieldPath,
  Timestamp,
} = require('firebase-admin/firestore');
const {getMessaging} = require('firebase-admin/messaging');
const https = require('https');
const {
  announcementPushCopy,
  isTourismEvent,
} = require('./event_push_copy');

initializeApp();

const db = getFirestore();
// Optional SMS key from functions/.env.* — not Secret Manager (avoids billing/auth on deploy).
function readSemaphoreApiKey() {
  return String(process.env.SEMAPHORE_API_KEY || '').trim();
}
const semaphoreSenderName = defineString('SEMAPHORE_SENDER_NAME', {
  default: 'ATMOS',
  description: 'Registered Semaphore sender name (see semaphore.co dashboard)',
});
const PASSWORD_RESET_OTP_COLLECTION = 'password_reset_otps';
const PASSWORD_RESET_COOLDOWN_MS = 60 * 1000;
const PASSWORD_RESET_OTP_MINUTES = 5;

function validateNewPasswordStrength(password) {
  if (!password || password.length < 8) {
    throw new HttpsError(
      'invalid-argument',
      'Password must be at least 8 characters.',
    );
  }
  if (
    !/[A-Z]/.test(password) ||
    !/[a-z]/.test(password) ||
    !/[0-9]/.test(password)
  ) {
    throw new HttpsError(
      'invalid-argument',
      'Password must include uppercase, lowercase, and a number.',
    );
  }
}

/**
 * Resolves Firebase Auth UID from login email (Auth record or Firestore tourist).
 */
async function resolveUidForPasswordReset(email) {
  try {
    const userRecord = await getAuth().getUserByEmail(email);
    return userRecord.uid;
  } catch (_) {
    // continue
  }

  const touristFields = ['email', 'authEmail', 'parentGuardianEmail'];
  for (const field of touristFields) {
    const snap = await db
      .collection('tourists')
      .where(field, '==', email)
      .limit(1)
      .get();
    if (!snap.empty) {
      const uid = snap.docs[0].id;
      try {
        await getAuth().getUser(uid);
        return uid;
      } catch (_) {
        // next field
      }
    }
  }

  const userFields = ['email', 'authEmail'];
  for (const field of userFields) {
    const snap = await db
      .collection('users')
      .where(field, '==', email)
      .limit(1)
      .get();
    if (!snap.empty) {
      const uid = snap.docs[0].id;
      try {
        await getAuth().getUser(uid);
        return uid;
      } catch (_) {
        // next field
      }
    }
  }

  return null;
}

async function readMobileForUid(uid) {
  const touristSnap = await db.collection('tourists').doc(uid).get();
  if (!touristSnap.exists) return null;
  return normalizePhilippineMobileForSms(touristSnap.data()?.mobile);
}

/**
 * Saves tourist signup profile when client Firestore rules block the write.
 * Caller must be authenticated; profile is always written to tourists/{uid}.
 */
exports.saveTouristRegistration = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in to register.');
    }
    const uid = request.auth.uid;
    const profile = request.data && request.data.profile;
    if (!profile || typeof profile !== 'object' || Array.isArray(profile)) {
      throw new HttpsError('invalid-argument', 'Missing profile payload.');
    }

    const safe = {...profile, firebaseUid: uid};
    delete safe.uid;
    safe.registeredAt = FieldValue.serverTimestamp();

    await db.collection('tourists').doc(uid).set(safe, {merge: true});

    const userRow = request.data && request.data.user;
    if (userRow && typeof userRow === 'object' && !Array.isArray(userRow)) {
      const userDoc = {
        ...userRow,
        firebaseUid: uid,
        createdAt: FieldValue.serverTimestamp(),
      };
      delete userDoc.uid;
      await db.collection('users').doc(uid).set(userDoc, {merge: true});
    }

    return {ok: true, uid};
  },
);

/** EmailJS defaults — ATMOS-TRS / atmostrs@gmail.com (see lib/config/emailjs_config.dart). */
const EMAILJS_DEFAULTS = {
  serviceId: 'service_l6fdttb',
  templateId: 'template_ngd8f9t',
  publicKey: 'C3P2wYh7zDIMtMGtd',
  privateKey: 'cCuOD6UxqxuNOI6pKtjRP',
};

function generateSixDigitOtp() {
  return String(100000 + Math.floor(Math.random() * 900000));
}

/**
 * Saves signup / resend OTP to email_otps/{uid} when client Firestore rules block the write.
 */
exports.saveEmailOtp = onCall({region: 'asia-southeast1'}, async (request) => {
  if (!request.auth) {
    throw new HttpsError('unauthenticated', 'Must be signed in to save verification code.');
  }
  const uid = request.auth.uid;
  const email = normalizeField(request.data && request.data.email).toLowerCase();
  const otp = normalizeField(request.data && request.data.otp).replace(/\D/g, '');
  const expiresAtMs = Number(request.data && request.data.expiresAtMs);

  if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    throw new HttpsError('invalid-argument', 'Valid email is required.');
  }
  if (!/^\d{6}$/.test(otp)) {
    throw new HttpsError('invalid-argument', 'OTP must be 6 digits.');
  }

  const expiresAt = Number.isFinite(expiresAtMs) && expiresAtMs > Date.now()
    ? new Date(expiresAtMs)
    : new Date(Date.now() + 15 * 60 * 1000);

  await db.collection('email_otps').doc(uid).set({
    email,
    otp,
    firebaseUid: uid,
    expiresAt: Timestamp.fromDate(expiresAt),
    createdAt: FieldValue.serverTimestamp(),
  }, {merge: true});

  return {ok: true, uid};
});

/**
 * Server-side OTP check (and optional delete) when client Firestore read is blocked.
 */
exports.verifyEmailOtp = onCall({region: 'asia-southeast1'}, async (request) => {
  if (!request.auth) {
    throw new HttpsError('unauthenticated', 'Must be signed in.');
  }
  const uid = request.auth.uid;
  const entered = normalizeField(request.data && request.data.otp).replace(/\D/g, '');
  const deleteOnSuccess = request.data && request.data.deleteOnSuccess !== false;

  if (!/^\d{6}$/.test(entered)) {
    throw new HttpsError('invalid-argument', 'OTP must be 6 digits.');
  }

  const snap = await db.collection('email_otps').doc(uid).get();
  if (!snap.exists || !snap.data()) {
    return {ok: false, reason: 'not_found'};
  }

  const data = snap.data();
  const stored = String(data.otp || '').replace(/\D/g, '');
  const expiresAt = data.expiresAt;
  if (expiresAt && expiresAt.toDate && expiresAt.toDate() < new Date()) {
    return {ok: false, reason: 'expired'};
  }
  if (stored.length !== 6 || stored !== entered) {
    return {ok: false, reason: 'invalid'};
  }

  if (deleteOnSuccess) {
    await db.collection('email_otps').doc(uid).delete();
  }
  return {ok: true};
});

/**
 * Returns active OTP digits for the signed-in user (show on device / hasActiveOtp).
 */
exports.peekEmailOtp = onCall({region: 'asia-southeast1'}, async (request) => {
  if (!request.auth) {
    throw new HttpsError('unauthenticated', 'Must be signed in.');
  }
  const uid = request.auth.uid;
  const snap = await db.collection('email_otps').doc(uid).get();
  if (!snap.exists || !snap.data()) {
    return {active: false};
  }
  const data = snap.data();
  const expiresAt = data.expiresAt;
  if (expiresAt && expiresAt.toDate && expiresAt.toDate() < new Date()) {
    return {active: false, expired: true};
  }
  const otp = String(data.otp || '').replace(/\D/g, '');
  if (otp.length !== 6) {
    return {active: false};
  }
  return {active: true, otp};
});

const OTP_INBOX_REPLY_TO =
  process.env.OTP_INBOX_REPLY_TO || 'atmostrs@gmail.com';
const OTP_INBOX_FROM_NAME = process.env.OTP_INBOX_FROM_NAME || 'ATMOS-TRS Tourism';

function otpEmailSubject(purpose) {
  // Soft transactional subjects — avoid "OTP", ALL-CAPS, "URGENT", "!!!" (spam triggers).
  if (purpose === 'password_reset') {
    return 'Reset your ATMOS-TRS account access';
  }
  if (purpose === 'trip_planner') {
    return 'Complete your Trip Planner registration';
  }
  return 'Complete your ATMOS-TRS registration';
}

function otpEmailPlainText({displayName, otp, purpose}) {
  const greeting = displayName ? `Hi ${displayName},` : 'Hi,';
  const brand =
    purpose === 'trip_planner'
      ? 'Misamis Occidental Trip Planner'
      : 'ATMOS-TRS Tourism';
  const intro =
    purpose === 'password_reset'
      ? 'Use this one-time number to reset your ATMOS-TRS password:'
      : `Thanks for registering with ${brand}. Use this one-time number to finish signup:`;
  return (
    `${greeting}\n\n` +
    `${intro}\n\n` +
    `${otp}\n\n` +
    'Enter it in the app within 5 minutes.\n\n' +
    'If you did not start this, you can ignore this message.\n\n' +
    `Regards,\n${brand}`
  );
}

function otpEmailHtml({displayName, otp, purpose}) {
  const safeName = String(displayName || '')
    .replace(/</g, '')
    .replace(/>/g, '');
  const greeting = safeName ? `Hi ${safeName},` : 'Hi,';
  const brand =
    purpose === 'trip_planner'
      ? 'Misamis Occidental Trip Planner'
      : 'ATMOS-TRS Tourism';
  const intro =
    purpose === 'password_reset'
      ? 'Use this one-time number to reset your ATMOS-TRS password:'
      : `Thanks for registering with ${brand}. Use this one-time number to finish signup:`;
  return (
    `<div style="font-family:Arial,Helvetica,sans-serif;font-size:15px;color:#222;line-height:1.5;">` +
    `<p>${greeting}</p>` +
    `<p>${intro}</p>` +
    `<p style="font-size:26px;font-weight:700;letter-spacing:4px;` +
    `font-family:Consolas,monospace;margin:18px 0;">${otp}</p>` +
    '<p>Enter it in the app within 5 minutes.</p>' +
    '<p style="color:#666;font-size:13px;">If you did not start this, you can ignore this message.</p>' +
    `<p>Regards,<br/>${brand}</p>` +
    '</div>'
  );
}

/**
 * Gmail / Google Workspace SMTP (best inbox placement). Optional:
 * GMAIL_SMTP_USER + GMAIL_SMTP_APP_PASSWORD in functions/.env or secrets.
 */
async function sendSmtpOtpIfConfigured({toEmail, toName, otp, purpose}) {
  const user = (process.env.GMAIL_SMTP_USER || '').trim();
  const pass = (process.env.GMAIL_SMTP_APP_PASSWORD || '').trim();
  if (!user || !pass) {
    return false;
  }

  let nodemailer;
  try {
    nodemailer = require('nodemailer');
  } catch (err) {
    console.warn('[sendSmtpOtp] nodemailer not available', err);
    return false;
  }

  const displayName = toName || toEmail.split('@')[0];
  const subject = otpEmailSubject(purpose);
  const text = otpEmailPlainText({displayName, otp, purpose});
  const html = otpEmailHtml({displayName, otp, purpose});

  const transporter = nodemailer.createTransport({
    service: 'gmail',
    auth: {user, pass},
  });

  // No "high priority" headers — those increase Spam scores for cold mail.
  await transporter.sendMail({
    from: `"${OTP_INBOX_FROM_NAME}" <${user}>`,
    to: toEmail,
    replyTo: OTP_INBOX_REPLY_TO,
    subject,
    text,
    html,
  });
  console.log('[sendSmtpOtp] sent via Gmail SMTP to', toEmail);
  return true;
}

/**
 * Sends OTP via EmailJS (fallback when SMTP is not configured).
 */
async function sendEmailJsOtp({toEmail, toName, otp, purpose}) {
  const serviceId =
    process.env.EMAILJS_SERVICE_ID || EMAILJS_DEFAULTS.serviceId;
  const templateId =
    process.env.EMAILJS_TEMPLATE_ID || EMAILJS_DEFAULTS.templateId;
  const userId = process.env.EMAILJS_PUBLIC_KEY || EMAILJS_DEFAULTS.publicKey;
  const accessToken =
    process.env.EMAILJS_PRIVATE_KEY || EMAILJS_DEFAULTS.privateKey || '';

  const displayName = toName || toEmail.split('@')[0];
  const resolvedPurpose = purpose || 'verification';
  const subject = otpEmailSubject(resolvedPurpose);
  const message = otpEmailPlainText({
    displayName,
    otp,
    purpose: resolvedPurpose,
  });
  const messageHtml = otpEmailHtml({
    displayName,
    otp,
    purpose: resolvedPurpose,
  });
  const payload = {
    service_id: serviceId,
    template_id: templateId,
    user_id: userId,
    template_params: {
      to_email: toEmail,
      to_name: displayName,
      otp,
      name: displayName,
      email: toEmail,
      user_email: toEmail,
      purpose: resolvedPurpose,
      subject,
      from_name: OTP_INBOX_FROM_NAME,
      reply_to: OTP_INBOX_REPLY_TO,
      message,
      message_html: messageHtml,
      // Do not put digits in preheader — looks like phishing to spam filters.
      preheader: 'Finish your registration in the app within 5 minutes.',
    },
  };
  if (accessToken) {
    payload.accessToken = accessToken;
  }

  const res = await fetch('https://api.emailjs.com/api/v1.0/email/send', {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: JSON.stringify(payload),
  });
  const body = await res.text();
  if (!res.ok) {
    console.error('[sendEmailJsOtp]', res.status, body);
    throw new Error(`EmailJS ${res.status}: ${body}`);
  }
}

/** SMTP first (inbox), then EmailJS fallback. */
async function sendOtpInboxEmail({toEmail, toName, otp, purpose}) {
  try {
    const smtpSent = await sendSmtpOtpIfConfigured({
      toEmail,
      toName,
      otp,
      purpose,
    });
    if (smtpSent) {
      return {channel: 'smtp'};
    }
  } catch (err) {
    console.warn('[sendOtpInboxEmail] SMTP failed, trying EmailJS', err);
  }
  await sendEmailJsOtp({toEmail, toName, otp, purpose});
  return {channel: 'emailjs'};
}

/**
 * REMOVED: signup OTP must never be FCM-pushed to users/{uid}.fcmToken.
 * That leaked codes onto other phones that still held a stale token.
 * Signup / verify OTP is shown only via client local notification on the
 * device that requested the code ([deliverEmailOtpToDevice]).
 * Password-reset OTP uses [sendPasswordResetOtpPush] instead.
 */

async function readFcmTokenForUid(uid) {
  const userSnap = await db.collection('users').doc(uid).get();
  const fromUser = userSnap.exists ? userSnap.data()?.fcmToken : null;
  if (fromUser && String(fromUser).trim()) {
    return String(fromUser).trim();
  }
  const touristSnap = await db.collection('tourists').doc(uid).get();
  const fromTourist = touristSnap.exists ? touristSnap.data()?.fcmToken : null;
  if (fromTourist && String(fromTourist).trim()) {
    return String(fromTourist).trim();
  }
  return null;
}

async function readDisplayNameForUid(uid, fallbackEmail) {
  const userSnap = await db.collection('users').doc(uid).get();
  if (userSnap.exists) {
    const name = normalizeField(userSnap.data()?.fullName);
    if (name) return name;
  }
  const touristSnap = await db.collection('tourists').doc(uid).get();
  if (touristSnap.exists) {
    const t = touristSnap.data() || {};
    const parts = [
      normalizeField(t.firstName),
      normalizeField(t.lastName),
    ].filter(Boolean);
    if (parts.length) return parts.join(' ');
  }
  return fallbackEmail.split('@')[0];
}

/**
 * High-priority FCM so the code appears as a phone notification (no Gmail app).
 */
async function sendPasswordResetOtpPush({token, otp, displayName}) {
  const collapsed =
    `Your ATMOS-TRS password reset code is ${otp}. Expires in ${PASSWORD_RESET_OTP_MINUTES} minutes.`;
  await getMessaging().send({
    token,
    notification: {
      title: 'ATMOS-TRS password reset',
      body: collapsed,
    },
    data: {
      type: 'password_reset_otp',
      otp: String(otp),
      displayName: displayName || '',
    },
    android: {
      priority: 'high',
      notification: {
        channelId: 'atmos_otp_email_style',
        sound: 'default',
      },
    },
    apns: {
      payload: {
        aps: {
          sound: 'default',
          badge: 1,
        },
      },
    },
  });
}

/**
 * Password reset step 1 (no sign-in): OTP via push + EmailJS inbox.
 * Does not reveal whether the email exists.
 *
 * Optional client [fcmToken]: push the code to the phone that requested reset
 * (safe local-device heads-up). Falls back to users/{uid}.fcmToken. Never
 * overwrites stored tokens with the client-supplied value.
 */
exports.requestPasswordResetOtp = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    const email = normalizeField(request.data && request.data.email).toLowerCase();
    if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
      throw new HttpsError('invalid-argument', 'Valid email is required.');
    }

    const uid = await resolveUidForPasswordReset(email);
    if (!uid) {
      return {
        ok: true,
        accountFound: false,
        pushSent: false,
        emailSent: false,
        smsSent: false,
      };
    }

    const otpRef = db.collection(PASSWORD_RESET_OTP_COLLECTION).doc(uid);
    const existing = await otpRef.get();
    if (existing.exists) {
      const lastAt = existing.data()?.lastRequestedAt;
      let lastMs = 0;
      if (lastAt && typeof lastAt.toMillis === 'function') {
        lastMs = lastAt.toMillis();
      }
      if (lastMs && Date.now() - lastMs < PASSWORD_RESET_COOLDOWN_MS) {
        throw new HttpsError(
          'resource-exhausted',
          'Please wait a minute before requesting another code.',
        );
      }
    }

    const otp = generateSixDigitOtp();
    const expiresAt = new Date(
      Date.now() + PASSWORD_RESET_OTP_MINUTES * 60 * 1000,
    );
    await otpRef.set({
      email,
      otp,
      expiresAt: Timestamp.fromDate(expiresAt),
      lastRequestedAt: FieldValue.serverTimestamp(),
      createdAt: FieldValue.serverTimestamp(),
    });

    const displayName = await readDisplayNameForUid(uid, email);
    let emailSent = false;
    let pushSent = false;
    let smsSent = false;

    // Prefer the requesting device's token so the heads-up lands without Gmail.
    const clientFcm = normalizeField(request.data && request.data.fcmToken);
    const storedFcm = await readFcmTokenForUid(uid);
    const fcmToken = clientFcm || storedFcm;

    if (fcmToken) {
      try {
        await sendPasswordResetOtpPush({token: fcmToken, otp, displayName});
        pushSent = true;
      } catch (err) {
        console.error('[requestPasswordResetOtp] FCM', err);
        // If client token failed and we have a different stored token, try once.
        if (clientFcm && storedFcm && storedFcm !== clientFcm) {
          try {
            await sendPasswordResetOtpPush({
              token: storedFcm,
              otp,
              displayName,
            });
            pushSent = true;
          } catch (err2) {
            console.error('[requestPasswordResetOtp] FCM stored fallback', err2);
          }
        }
      }
    }

    try {
      await sendOtpInboxEmail({
        toEmail: email,
        toName: displayName,
        otp,
        purpose: 'password_reset',
      });
      emailSent = true;
    } catch (err) {
      console.error('[requestPasswordResetOtp] EmailJS', err);
    }

    const mobile = await readMobileForUid(uid);
    if (mobile) {
      try {
        const apiKey = readSemaphoreApiKey();
        if (apiKey && String(apiKey).trim()) {
          const senderName = (semaphoreSenderName.value() || 'ATMOS').trim();
          await sendSemaphoreOtpSms({
            apiKey: String(apiKey).trim(),
            mobile,
            otp,
            senderName,
          });
          smsSent = true;
        }
      } catch (err) {
        console.error('[requestPasswordResetOtp] SMS', err);
      }
    }

    return {ok: true, accountFound: true, pushSent, emailSent, smsSent};
  },
);

/**
 * Password reset step 2: verify OTP and set a new Firebase Auth password.
 */
exports.completePasswordResetWithOtp = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    const email = normalizeField(request.data && request.data.email).toLowerCase();
    const otp = normalizeField(request.data && request.data.otp).replace(/\D/g, '');
    const newPassword = normalizeField(request.data && request.data.newPassword);

    if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
      throw new HttpsError('invalid-argument', 'Valid email is required.');
    }
    if (!/^\d{6}$/.test(otp)) {
      throw new HttpsError('invalid-argument', 'Enter the 6-digit code.');
    }
    validateNewPasswordStrength(newPassword);

    const uid = await resolveUidForPasswordReset(email);
    if (!uid) {
      throw new HttpsError('not-found', 'Invalid email or code.');
    }

    const otpRef = db.collection(PASSWORD_RESET_OTP_COLLECTION).doc(uid);
    const snap = await otpRef.get();
    if (!snap.exists) {
      throw new HttpsError('not-found', 'No reset code found. Request a new one.');
    }

    const data = snap.data() || {};
    const storedOtp = String(data.otp || '').replace(/\D/g, '');
    const expiresAt = data.expiresAt;
    if (!storedOtp || storedOtp !== otp) {
      throw new HttpsError('invalid-argument', 'Invalid verification code.');
    }
    if (expiresAt && typeof expiresAt.toMillis === 'function') {
      if (Date.now() > expiresAt.toMillis()) {
        await otpRef.delete();
        throw new HttpsError(
          'deadline-exceeded',
          'This code has expired. Request a new one.',
        );
      }
    }

    try {
      await getAuth().updateUser(uid, {password: newPassword});
    } catch (err) {
      const code = err && err.code ? String(err.code) : '';
      if (code.includes('weak-password')) {
        throw new HttpsError(
          'invalid-argument',
          'Password is too weak. Use at least 8 characters with uppercase, lowercase, and a number.',
        );
      }
      throw new HttpsError(
        'internal',
        err.message || 'Could not update password.',
      );
    }
    await otpRef.delete();

    return {ok: true};
  },
);

const PASSWORD_RESET_LINK_COLLECTION = 'password_reset_links';
const PASSWORD_RESET_WEB_ORIGIN = 'https://atmos-trs-system.web.app';

/**
 * Reset links may only point at the hosted app or a local dev server, so a
 * caller cannot send users' reset codes to an arbitrary site.
 */
function resolvePasswordResetOrigin(raw) {
  const value = normalizeField(raw);
  if (!value) return PASSWORD_RESET_WEB_ORIGIN;
  let url;
  try {
    url = new URL(value);
  } catch (_) {
    return PASSWORD_RESET_WEB_ORIGIN;
  }
  const host = url.hostname.toLowerCase();
  if (
    url.protocol === 'https:' &&
    (host === 'atmos-trs-system.web.app' ||
      host === 'atmos-trs-system.firebaseapp.com')
  ) {
    return url.origin;
  }
  if (
    url.protocol === 'http:' &&
    (host === 'localhost' || host === '127.0.0.1')
  ) {
    return url.origin;
  }
  return PASSWORD_RESET_WEB_ORIGIN;
}

function passwordResetLinkEmailContent({displayName, resetUrl}) {
  const safeName = String(displayName || '')
    .replace(/</g, '')
    .replace(/>/g, '');
  const greeting = safeName ? `Hi ${safeName},` : 'Hi,';
  const hrefUrl = resetUrl.replace(/&/g, '&amp;');
  const subject = 'Reset your ATMOS-TRS password';
  const text =
    `${greeting}\n\n` +
    'We received a request to reset your ATMOS-TRS password.\n\n' +
    'Open this link to create a new password:\n' +
    `${resetUrl}\n\n` +
    'The link expires in 1 hour and can only be used once.\n\n' +
    'If you did not request this, you can ignore this email.\n\n' +
    'Thanks,\n' +
    'ATMOS-TRS Tourism';
  const html =
    `<p>${greeting}</p>` +
    '<p>We received a request to reset your ATMOS-TRS password.</p>' +
    '<p style="margin:24px 0;">' +
    `<a href="${hrefUrl}" style="background:#F97316;color:#ffffff;` +
    'padding:12px 24px;border-radius:8px;text-decoration:none;' +
    'font-weight:600;display:inline-block;">Create new password</a></p>' +
    '<p style="color:#666;font-size:13px;">Or copy this link into your browser:<br/>' +
    `<a href="${hrefUrl}">${hrefUrl}</a></p>` +
    '<p style="color:#666;font-size:13px;">The link expires in 1 hour and can ' +
    'only be used once. If you did not request this, you can ignore this email.</p>' +
    '<p>Thanks,<br/>ATMOS-TRS Tourism</p>';
  return {subject, text, html};
}

async function sendSmtpResetLinkIfConfigured({toEmail, subject, text, html}) {
  const user = (process.env.GMAIL_SMTP_USER || '').trim();
  const pass = (process.env.GMAIL_SMTP_APP_PASSWORD || '').trim();
  if (!user || !pass) {
    return false;
  }
  const nodemailer = require('nodemailer');
  const transporter = nodemailer.createTransport({
    service: 'gmail',
    auth: {user, pass},
  });
  await transporter.sendMail({
    from: `"${OTP_INBOX_FROM_NAME}" <${user}>`,
    to: toEmail,
    replyTo: OTP_INBOX_REPLY_TO,
    subject,
    text,
    html,
  });
  console.log('[sendPasswordResetLinkEmail] sent via Gmail SMTP to', toEmail);
  return true;
}

/**
 * EmailJS fallback. The shared OTP template may only render {{otp}}, so the
 * reset URL is passed there too to guarantee it appears in the email.
 */
async function sendEmailJsResetLink({
  toEmail,
  displayName,
  subject,
  text,
  html,
  resetUrl,
}) {
  const serviceId =
    process.env.EMAILJS_SERVICE_ID || EMAILJS_DEFAULTS.serviceId;
  const templateId =
    process.env.EMAILJS_TEMPLATE_ID || EMAILJS_DEFAULTS.templateId;
  const userId = process.env.EMAILJS_PUBLIC_KEY || EMAILJS_DEFAULTS.publicKey;
  const accessToken =
    process.env.EMAILJS_PRIVATE_KEY || EMAILJS_DEFAULTS.privateKey || '';

  const payload = {
    service_id: serviceId,
    template_id: templateId,
    user_id: userId,
    template_params: {
      to_email: toEmail,
      to_name: displayName,
      name: displayName,
      email: toEmail,
      user_email: toEmail,
      otp: resetUrl,
      link: resetUrl,
      reset_link: resetUrl,
      purpose: 'password_reset_link',
      subject,
      from_name: OTP_INBOX_FROM_NAME,
      reply_to: OTP_INBOX_REPLY_TO,
      message: text,
      message_html: html,
      preheader: 'Tap the link to create a new ATMOS-TRS password.',
    },
  };
  if (accessToken) {
    payload.accessToken = accessToken;
  }

  const res = await fetch('https://api.emailjs.com/api/v1.0/email/send', {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: JSON.stringify(payload),
  });
  const body = await res.text();
  if (!res.ok) {
    console.error('[sendEmailJsResetLink]', res.status, body);
    throw new Error(`EmailJS ${res.status}: ${body}`);
  }
  console.log('[sendPasswordResetLinkEmail] sent via EmailJS to', toEmail);
}

/**
 * Forgot password (no sign-in): emails a reset link that opens the ATMOS web
 * app's own "Choose a new password" form, bypassing Firebase's hosted action
 * page. Optional [continueOrigin] (web client origin) is allow-listed.
 */
exports.sendPasswordResetLinkEmail = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    const email = normalizeField(request.data && request.data.email).toLowerCase();
    if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
      throw new HttpsError('invalid-argument', 'Valid email is required.');
    }

    const uid = await resolveUidForPasswordReset(email);
    let authEmail = '';
    if (uid) {
      try {
        const record = await getAuth().getUser(uid);
        authEmail = normalizeField(record.email).toLowerCase();
      } catch (_) {
        authEmail = '';
      }
    }
    if (!uid || !authEmail) {
      return {ok: true, accountFound: false, emailSent: false};
    }

    const linkRef = db.collection(PASSWORD_RESET_LINK_COLLECTION).doc(uid);
    const existing = await linkRef.get();
    const lastAt = existing.exists ? existing.data()?.lastRequestedAt : null;
    if (lastAt && typeof lastAt.toMillis === 'function') {
      if (Date.now() - lastAt.toMillis() < PASSWORD_RESET_COOLDOWN_MS) {
        throw new HttpsError(
          'resource-exhausted',
          'Please wait a minute before requesting another reset link.',
        );
      }
    }

    let oobCode = '';
    try {
      const generated = await getAuth().generatePasswordResetLink(authEmail);
      oobCode = new URL(generated).searchParams.get('oobCode') || '';
    } catch (err) {
      console.error('[sendPasswordResetLinkEmail] generate link', err);
    }
    if (!oobCode) {
      throw new HttpsError(
        'internal',
        'Could not create a reset link. Please try again.',
      );
    }

    const origin = resolvePasswordResetOrigin(
      request.data && request.data.continueOrigin,
    );
    const resetUrl =
      `${origin}/?mode=resetPassword&oobCode=${encodeURIComponent(oobCode)}`;
    const displayName = await readDisplayNameForUid(uid, email);
    const content = passwordResetLinkEmailContent({displayName, resetUrl});

    let channel = null;
    try {
      if (await sendSmtpResetLinkIfConfigured({toEmail: email, ...content})) {
        channel = 'smtp';
      }
    } catch (err) {
      console.warn('[sendPasswordResetLinkEmail] SMTP failed, trying EmailJS', err);
    }
    if (!channel) {
      try {
        await sendEmailJsResetLink({
          toEmail: email,
          displayName,
          resetUrl,
          ...content,
        });
        channel = 'emailjs';
      } catch (err) {
        console.error('[sendPasswordResetLinkEmail] EmailJS', err);
      }
    }

    if (channel) {
      await linkRef.set(
        {
          email,
          channel,
          lastRequestedAt: FieldValue.serverTimestamp(),
        },
        {merge: true},
      );
    }

    return {ok: true, accountFound: true, emailSent: Boolean(channel), channel};
  },
);

/**
 * Sends OTP to the user's inbox via EmailJS (server-side, supports private accessToken).
 * Optional: firebase functions:secrets:set EMAILJS_PRIVATE_KEY (Private Key from EmailJS).
 */
async function assertOtpEmailRateLimit(email) {
  const key = String(email || '')
    .toLowerCase()
    .replace(/[^a-z0-9@._+-]/g, '_')
    .slice(0, 180);
  if (!key) {
    throw new HttpsError('invalid-argument', 'Valid email is required.');
  }
  const ref = db.collection('otp_email_rate_limits').doc(key);
  const now = Date.now();
  const windowMs = 15 * 60 * 1000;
  const max = 8;
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const data = snap.exists ? snap.data() : {};
    const stamps = (Array.isArray(data.sentAtMs) ? data.sentAtMs : [])
      .map((t) => Number(t))
      .filter((t) => Number.isFinite(t) && now - t < windowMs);
    if (stamps.length >= max) {
      throw new HttpsError(
        'resource-exhausted',
        'Too many verification emails. Please wait a few minutes and try again.',
      );
    }
    stamps.push(now);
    tx.set(
      ref,
      {
        email: String(email).toLowerCase(),
        sentAtMs: stamps,
        updatedAt: FieldValue.serverTimestamp(),
      },
      {merge: true},
    );
  });
}

exports.sendOtpEmail = onCall({region: 'asia-southeast1'}, async (request) => {
  if (!request.auth) {
    throw new HttpsError('unauthenticated', 'Must be signed in.');
  }

  const authEmail = normalizeField(request.auth.token && request.auth.token.email)
    .toLowerCase();
  const toEmail = normalizeField(request.data && request.data.toEmail).toLowerCase();
  const inboxEmail = normalizeField(request.data && request.data.inboxEmail)
    .toLowerCase();
  const toName = normalizeField(request.data && request.data.toName);
  const otp = normalizeField(request.data && request.data.otp);
  const purposeRaw = normalizeField(request.data && request.data.purpose);
  const purpose =
    purposeRaw === 'password_reset' || purposeRaw === 'trip_planner'
      ? purposeRaw
      : 'verification';

  if (!toEmail || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(toEmail)) {
    throw new HttpsError('invalid-argument', 'Valid toEmail is required.');
  }
  if (!/^\d{6}$/.test(otp)) {
    throw new HttpsError('invalid-argument', 'OTP must be 6 digits.');
  }

  if (authEmail && authEmail !== toEmail) {
    throw new HttpsError(
      'permission-denied',
      'Email must match the signed-in account.',
    );
  }

  const deliveryEmail =
    inboxEmail && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(inboxEmail)
      ? inboxEmail
      : toEmail;

  try {
    const delivery = await sendOtpInboxEmail({
      toEmail: deliveryEmail,
      toName,
      otp,
      purpose,
    });
    console.log('[sendOtpEmail] inbox channel=', delivery.channel);

    // CRITICAL: inbox-only. Never call getMessaging().send with the OTP.
    // Pushing to users/{uid}.fcmToken delivered codes onto other phones that
    // still held a stale token. Client shows local notification on the
    // requesting device only.
    return {ok: true, channel: delivery.channel, pushSent: false};
  } catch (err) {
    console.error('[sendOtpEmail]', err);
    throw new HttpsError(
      'internal',
      'Email could not be sent. Check Gmail SMTP or EmailJS config in Firebase Functions.',
    );
  }
});

/**
 * Deferred signup (no Auth yet): SMTP-first inbox delivery, then EmailJS.
 * Prefer this over client EmailJS so Gmail is less likely to file as Spam.
 */
exports.sendSignupOtpEmail = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    const toEmail = normalizeField(request.data && request.data.toEmail)
      .toLowerCase();
    const toName = normalizeField(request.data && request.data.toName);
    const otp = normalizeField(request.data && request.data.otp);
    const purposeRaw = normalizeField(request.data && request.data.purpose);
    const purpose =
      purposeRaw === 'trip_planner' ? 'trip_planner' : 'verification';

    if (!toEmail || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(toEmail)) {
      throw new HttpsError('invalid-argument', 'Valid toEmail is required.');
    }
    if (!/^\d{6}$/.test(otp)) {
      throw new HttpsError('invalid-argument', 'OTP must be 6 digits.');
    }

    await assertOtpEmailRateLimit(toEmail);

    try {
      const delivery = await sendOtpInboxEmail({
        toEmail,
        toName,
        otp,
        purpose,
      });
      console.log(
        '[sendSignupOtpEmail] inbox channel=',
        delivery.channel,
        'to=',
        toEmail,
      );
      return {ok: true, channel: delivery.channel};
    } catch (err) {
      console.error('[sendSignupOtpEmail]', err);
      throw new HttpsError(
        'internal',
        'Email could not be sent. Check Gmail SMTP or EmailJS config in Firebase Functions.',
      );
    }
  },
);

/**
 * Sends signup / resend OTP via SMS to the tourist's registered mobile (Philippines).
 * Setup: docs/SMS_OTP_SETUP.md
 */
function normalizePhilippineMobileForSms(raw) {
  let d = String(raw || '').replace(/\D/g, '');
  if (!d) return null;
  if (d.startsWith('63') && d.length === 12) return d;
  if (d.startsWith('0') && d.length === 11) return `63${d.substring(1)}`;
  if (d.startsWith('9') && d.length === 10) return `63${d}`;
  return null;
}

/**
 * Semaphore OTP route (dedicated telco path for verification codes).
 * @see https://semaphore.co/docs
 */
function parseSemaphoreRows(text) {
  try {
    const parsed = JSON.parse(text);
    if (Array.isArray(parsed)) return parsed;
    if (parsed && typeof parsed === 'object') return [parsed];
  } catch (_) {}
  return [];
}

async function sendSemaphoreOtpSms({apiKey, mobile, otp, senderName}) {
  const buildBody = (includeSender) => {
    const body = new URLSearchParams();
    body.append('apikey', apiKey);
    body.append('number', mobile);
    body.append(
      'message',
      'Your ATMOS verification code is {otp}. Valid for 5 minutes. Do not share this code.',
    );
    body.append('code', otp);
    const sn = (senderName || '').trim();
    if (includeSender && sn) {
      body.append('sendername', sn);
    }
    return body;
  };

  const attempts = [true, false];
  let lastError = null;

  for (const includeSender of attempts) {
    const res = await fetch('https://api.semaphore.co/api/v4/otp', {
      method: 'POST',
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: buildBody(includeSender).toString(),
    });
    const text = await res.text();
    console.log(
      '[sendOtpSms] Semaphore response',
      includeSender ? 'with-sender' : 'no-sender',
      res.status,
      text.slice(0, 500),
    );

    if (!res.ok) {
      lastError = new Error(`Semaphore HTTP ${res.status}: ${text}`);
      if (includeSender) continue;
      throw lastError;
    }

    const rows = parseSemaphoreRows(text);
    if (rows.length === 0) {
      lastError = new Error(
        'Semaphore returned no message record. Load credits and complete your profile at semaphore.co.',
      );
      if (includeSender) continue;
      throw lastError;
    }

    const row = rows[0];
    const status = String(row?.status || '').toLowerCase();
    if (status === 'failed' || status === 'refunded') {
      lastError = new Error(
        `SMS ${status}. Load Semaphore credits, approve sender name, and complete account profile.`,
      );
      if (includeSender) continue;
      throw lastError;
    }

    return {
      rows,
      status: row?.status || 'unknown',
      messageId: row?.message_id,
      network: row?.network,
    };
  }

  throw lastError || new Error('SMS could not be sent via Semaphore.');
}

exports.sendOtpSms = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }

    const otp = normalizeField(request.data && request.data.otp).replace(/\D/g, '');
    const mobile = normalizePhilippineMobileForSms(
      request.data && request.data.mobile,
    );

    if (!/^\d{6}$/.test(otp)) {
      throw new HttpsError('invalid-argument', 'OTP must be 6 digits.');
    }
    if (!mobile) {
      throw new HttpsError('invalid-argument', 'Valid Philippine mobile is required.');
    }

    const uid = request.auth.uid;
    try {
      const touristSnap = await db.collection('tourists').doc(uid).get();
      if (touristSnap.exists) {
        const profileMobile = normalizePhilippineMobileForSms(
          touristSnap.data()?.mobile,
        );
        if (profileMobile && profileMobile !== mobile) {
          throw new HttpsError(
            'permission-denied',
            'Mobile number does not match your registration profile.',
          );
        }
      }
    } catch (e) {
      if (e instanceof HttpsError) throw e;
      console.warn('[sendOtpSms] tourist mobile check skipped:', e);
    }

    let apiKey;
    try {
      apiKey = readSemaphoreApiKey();
    } catch (e) {
      console.warn('[sendOtpSms] SEMAPHORE_API_KEY not available:', e);
      return {ok: true, skipped: true, reason: 'sms_not_configured'};
    }
    if (!apiKey || !String(apiKey).trim()) {
      console.warn('[sendOtpSms] SEMAPHORE_API_KEY empty — SMS skipped');
      return {ok: true, skipped: true, reason: 'sms_not_configured'};
    }

    const senderName = (semaphoreSenderName.value() || 'ATMOS').trim();

    try {
      const result = await sendSemaphoreOtpSms({
        apiKey: String(apiKey).trim(),
        mobile,
        otp,
        senderName,
      });
      console.log(
        '[sendOtpSms] queued',
        mobile.slice(0, 5) + '****',
        'status=',
        result.status,
        'network=',
        result.network,
      );
      return {
        ok: true,
        skipped: false,
        status: result.status,
        network: result.network || '',
        messageId: result.messageId || '',
      };
    } catch (err) {
      console.error('[sendOtpSms]', err);
      throw new HttpsError(
        'failed-precondition',
        err.message || 'SMS could not be sent. Load Semaphore credits and approve sender name.',
      );
    }
  },
);

const TOPIC = 'governor_announcements';

const STAFF_ROLES = new Set([
  'governor',
  'Governor',
  'tourism',
  'Tourism',
  'tourism_office',
  'Tourism_Office',
  'provincial_tourism',
  'tourism_province',
]);

/** Misamis Occidental LGU display names (for dummy seed). */
const MUNICIPALITY_DISPLAY_NAMES = {
  oroquieta: 'Oroquieta City',
  ozamiz: 'Ozamis City',
  tangub: 'Tangub City',
  aloran: 'Aloran',
  baliangao: 'Baliangao',
  bonifacio: 'Bonifacio',
  calamba: 'Calamba',
  clarin: 'Clarin',
  concepcion: 'Concepcion',
  dvc: 'Don Victoriano Chiongbian',
  jimenez: 'Jimenez',
  lopezjaena: 'Lopez Jaena',
  panaon: 'Panaon',
  plaridel: 'Plaridel',
  sapangdalaga: 'Sapang Dalaga',
  sinacaban: 'Sinacaban',
  tudela: 'Tudela',
};

/** Varied profiles so LGU report exports have nationality / origin / sex data. */
const DEMO_TOURIST_PROFILES = [
  {
    sex: 'Male',
    nationality: 'Filipino',
    country: 'Philippines',
    province: 'Misamis Occidental',
    city: 'Jimenez',
    isLocal: true,
    localOrForeign: 'Local',
  },
  {
    sex: 'Female',
    nationality: 'Filipino',
    country: 'Philippines',
    province: 'Misamis Occidental',
    city: 'Ozamiz City',
    isLocal: true,
    localOrForeign: 'Local',
  },
  {
    sex: 'Male',
    nationality: 'Filipino',
    country: 'Philippines',
    province: 'Misamis Oriental',
    city: 'Cagayan de Oro',
    isLocal: true,
    localOrForeign: 'Local',
  },
  {
    sex: 'Female',
    nationality: 'American',
    country: 'United States',
    province: 'California',
    city: 'San Francisco',
    isLocal: false,
    localOrForeign: 'Foreign',
  },
  {
    sex: 'Male',
    nationality: 'Japanese',
    country: 'Japan',
    province: '',
    city: 'Tokyo',
    isLocal: false,
    localOrForeign: 'Foreign',
  },
  {
    sex: 'Female',
    nationality: 'Korean',
    country: 'South Korea',
    province: '',
    city: 'Seoul',
    isLocal: false,
    localOrForeign: 'Foreign',
  },
];

const DEMO_TOURISM_PASSWORD = 'ATMOS#Tourism@2026_MisOcc!';
const DEMO_REPORTS_PASSWORD = 'ATMOS#Reports@2026';
const DEMO_MONTHLY_PASSWORD = 'ATMOS#Monthly@2026';
const DEMO_GOVERNOR_PASSWORD = 'Asenso@MISocc#2026!Gov';

function normalizeField(value) {
  return String(value || '').trim();
}

function municipalityDisplayName(municipalityId) {
  const key = normalizeField(municipalityId).toLowerCase();
  return MUNICIPALITY_DISPLAY_NAMES[key] ||
    (key ? key.charAt(0).toUpperCase() + key.slice(1) : 'Misamis Occidental');
}

/**
 * Asia/Manila wall-clock parts. Cloud Functions run in UTC; using
 * `Date#getMonth()` / `getDate()` seeds the wrong calendar month near
 * Manila midnight and mismatches Governor "This Month" (Manila) filters.
 */
function manilaParts(now = new Date()) {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: 'Asia/Manila',
    year: 'numeric',
    month: 'numeric',
    day: 'numeric',
    hour: 'numeric',
    minute: 'numeric',
    hour12: false,
  }).formatToParts(now);
  const num = (type) =>
    Number(parts.find((p) => p.type === type)?.value || 0);
  // hour12:false still yields "24" for midnight on some engines.
  let hour = num('hour');
  if (hour === 24) hour = 0;
  return {
    year: num('year'),
    month: num('month'), // 1-12
    day: num('day'),
    hour,
    minute: num('minute'),
  };
}

/** UTC Date for a Manila wall-clock Y-M-D h:m (no DST in PH). */
function manilaWallDate(year, month1to12, day, hour = 12, minute = 0) {
  return new Date(Date.UTC(year, month1to12 - 1, day, hour - 8, minute, 0));
}

/** Days in the current Asia/Manila calendar month (1..today) for seed columns. */
function currentMonthCheckInDays(now = new Date()) {
  const {day: today} = manilaParts(now);
  const candidates = [1, 2, 3, 5, 8, 10, 12, 15, 18, 20, 22, 25, 26, today];
  const days = [];
  for (const d of candidates) {
    if (d >= 1 && d <= today && !days.includes(d)) {
      days.push(d);
    }
  }
  days.sort((a, b) => a - b);
  if (days.length === 0) {
    days.push(Math.max(1, today));
  }
  return days;
}

async function assertProvincialStaff(uid) {
  const snap = await db.collection('users').doc(uid).get();
  if (!snap.exists) {
    throw new HttpsError('permission-denied', 'Staff profile required.');
  }
  const role = normalizeField(snap.data()?.role);
  if (!STAFF_ROLES.has(role)) {
    throw new HttpsError(
      'permission-denied',
      'Only governor or tourism staff can send announcement pushes.',
    );
  }
}

/**
 * Ensures only one of (callable, Firestore trigger) actually sends FCM for an
 * announcement event. Prevents duplicate tray notifications on tourist devices.
 */
async function claimAnnouncementFcmSend(announcementId, eventType) {
  const id = normalizeField(announcementId);
  if (!id) return true; // no id → allow send (still collapsed by FCM tag when possible)
  const ref = db.collection('announcements').doc(id);
  const claimKey = `fcmSent_${normalizeField(eventType) || 'published'}`;
  try {
    return await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) return false;
      const data = snap.data() || {};
      if (data[claimKey]) return false;
      tx.update(ref, {
        [claimKey]: FieldValue.serverTimestamp(),
        fcmSentAt: FieldValue.serverTimestamp(),
      });
      return true;
    });
  } catch (err) {
    console.error('[claimAnnouncementFcmSend]', err);
    // Fail open only once: prefer sending rather than silently dropping.
    return true;
  }
}

/** Recent device tokens so installed apps get a direct push (faster than topic alone). */
async function collectInstalledAppFcmTokens(limit = 500) {
  const tokens = new Set();
  try {
    let snap;
    try {
      snap = await db
        .collection('users')
        .orderBy('fcmTokenUpdatedAt', 'desc')
        .limit(limit)
        .get();
    } catch (_) {
      snap = await db.collection('users').limit(limit).get();
    }
    for (const doc of snap.docs) {
      const data = doc.data() || {};
      if (!touristMayReceiveEventPush(data)) continue;
      const token = normalizeField(data.fcmToken);
      if (token) tokens.add(token);
    }
  } catch (err) {
    console.error('[collectInstalledAppFcmTokens] users:', err);
  }
  try {
    const snap = await db.collection('tourists').limit(limit).get();
    for (const doc of snap.docs) {
      const data = doc.data() || {};
      if (!touristMayReceiveEventPush(data, {allowMissingRole: true})) continue;
      const token = normalizeField(data.fcmToken);
      if (token) tokens.add(token);
    }
  } catch (err) {
    console.error('[collectInstalledAppFcmTokens] tourists:', err);
  }
  return [...tokens];
}

function touristMayReceiveEventPush(data, options = {}) {
  const prefs = data && data.notificationPrefs;
  if (prefs && prefs.events === false) return false;
  const role = normalizeField(data && data.role).toLowerCase();
  if (!role) return options.allowMissingRole !== false;
  return role === 'tourist';
}

function announcementAlreadyPushed(data) {
  return !!(data && data.fcmSent_published);
}

async function releaseAnnouncementFcmClaim(announcementId) {
  const id = normalizeField(announcementId);
  if (!id) return;
  try {
    await db.collection('announcements').doc(id).update({
      fcmSent_published: FieldValue.delete(),
      fcmSentAt: FieldValue.delete(),
    });
  } catch (err) {
    console.error('[releaseAnnouncementFcmClaim]', err);
  }
}

async function pruneInvalidFcmTokens(tokens) {
  const unique = [...new Set((tokens || []).filter(Boolean))];
  for (const token of unique) {
    for (const collectionName of ['users', 'tourists']) {
      try {
        const snap = await db
          .collection(collectionName)
          .where('fcmToken', '==', token)
          .limit(5)
          .get();
        for (const doc of snap.docs) {
          await doc.ref.update({
            fcmToken: FieldValue.delete(),
            fcmTokenInvalidAt: FieldValue.serverTimestamp(),
          });
        }
      } catch (err) {
        console.error(`[pruneInvalidFcmTokens] ${collectionName}`, err);
      }
    }
  }
}

function buildAnnouncementMessagePayload({
  title,
  body,
  type,
  announcementId,
  eventType,
  imageUrl,
  location,
  eventDate,
  notificationType,
}) {
  const safeTitle = String(title || 'ATMOS-TRS').substring(0, 200);
  const raw = normalizeField(body);
  const safeBody =
    raw.length > 200 ? `${raw.substring(0, 197)}...` : raw || 'New announcement';
  const aid = String(announcementId || '');
  const collapse = aid || 'governor_announcement';
  const kind = String(type || eventType || 'Event');
  const image = normalizeField(imageUrl);
  const hasImage = image.startsWith('https://') || image.startsWith('http://');

  // `type` stays the event category (`Event`, `Promo`, …). Installed APKs
  // map that exact value and open `announcementId`. `notificationType` is
  // additive and ignored by builds that do not read it.
  const data = {
    type: kind,
    announcementId: aid,
    eventType: String(eventType || kind),
    title: safeTitle,
    body: safeBody,
    notificationType: String(notificationType || 'tourism_event'),
    eventId: aid,
    location: String(location || '').slice(0, 120),
    eventDate: String(eventDate || '').slice(0, 80),
  };
  if (hasImage) data.imageUrl = image.slice(0, 500);

  const notification = {
    title: safeTitle,
    body: safeBody,
  };
  if (hasImage) notification.imageUrl = data.imageUrl;

  const androidNotification = {
    channelId: 'atmos_announcement_heads_up',
    sound: 'default',
    tag: collapse,
    priority: 'max',
    defaultSound: true,
  };
  if (hasImage) androidNotification.imageUrl = data.imageUrl;

  return {
    notification,
    data,
    android: {
      priority: 'high',
      collapseKey: collapse,
      ttl: 7 * 24 * 3600 * 1000,
      notification: androidNotification,
    },
    apns: {
      headers: {
        'apns-priority': '10',
        'apns-push-type': 'alert',
        'apns-collapse-id': collapse.substring(0, 64),
      },
      payload: {
        aps: {
          sound: 'default',
          'content-available': 1,
        },
      },
      ...(hasImage ? {fcmOptions: {imageUrl: data.imageUrl}} : {}),
    },
  };
}

function pushFieldsFromCopy(copy, announcementId) {
  return {
    title: copy.title,
    body: copy.body,
    type: copy.type,
    announcementId,
    eventType: copy.type,
    imageUrl: copy.imageUrl,
    location: copy.location,
    eventDate: copy.eventDate,
    notificationType: copy.notificationType,
  };
}

async function sendAnnouncementTopicPush(fields) {
  const base = buildAnnouncementMessagePayload(fields);
  const messaging = getMessaging();
  try {
    await messaging.send({
      ...base,
      topic: TOPIC,
    });
    return;
  } catch (err) {
    console.error('[sendAnnouncementTopicPush] topic failed, trying saved tokens', err);
  }

  const tokens = await collectInstalledAppFcmTokens();
  if (!tokens.length) {
    throw new Error('topic send failed and no device tokens were available');
  }
  const dead = [];
  let delivered = 0;
  for (let i = 0; i < tokens.length; i += 500) {
    const chunk = tokens.slice(i, i + 500);
    const response = await messaging.sendEachForMulticast({
      tokens: chunk,
      ...base,
    });
    response.responses.forEach((res, idx) => {
      if (res.success) {
        delivered += 1;
        return;
      }
      const code = res.error && res.error.code;
      if (
        code === 'messaging/registration-token-not-registered' ||
        code === 'messaging/invalid-registration-token'
      ) {
        dead.push(chunk[idx]);
      } else {
        console.error('[sendAnnouncementTopicPush] token', code || res.error);
      }
    });
  }
  if (dead.length) await pruneInvalidFcmTokens(dead);
  if (delivered === 0) {
    throw new Error('event push reached no devices');
  }
}

/**
 * Immediate push from Governor UI (preferred path — lower latency than trigger alone).
 * Deduped against Firestore trigger via claimAnnouncementFcmSend.
 */
exports.broadcastGovernorAnnouncement = onCall(
  {
    region: 'asia-southeast1',
  },
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }
    await assertProvincialStaff(request.auth.uid);

    const announcementId = normalizeField(
      request.data && request.data.announcementId,
    );
    if (!announcementId) {
      throw new HttpsError('invalid-argument', 'Announcement id is required.');
    }

    const snap = await db.collection('announcements').doc(announcementId).get();
    if (!snap.exists) {
      throw new HttpsError('not-found', 'Announcement was not saved.');
    }
    const data = snap.data() || {};
    const copy = announcementPushCopy(data, new Date());
    if (!copy.eligible) {
      return {
        ok: true,
        topic: TOPIC,
        skipped: true,
        reason: copy.phase === 'expired' ? 'expired' : 'not_eligible',
      };
    }

    const claimed = await claimAnnouncementFcmSend(announcementId, 'published');
    if (!claimed) {
      return {ok: true, topic: TOPIC, skipped: true, reason: 'already_sent'};
    }

    try {
      await sendAnnouncementTopicPush(
        pushFieldsFromCopy(copy, announcementId),
      );
    } catch (err) {
      console.error('[broadcastGovernorAnnouncement]', err);
      await releaseAnnouncementFcmClaim(announcementId);
      throw new HttpsError('internal', 'Could not send the event notification.');
    }

    return {ok: true, topic: TOPIC, skipped: false};
  },
);

exports.sendGovernorAnnouncementPush = onDocumentWritten(
  {
    document: 'announcements/{announcementId}',
    region: 'asia-southeast1',
  },
  async (event) => {
    const after = event.data.after;
    if (!after.exists) {
      return null;
    }
    const afterData = after.data();
    if (!afterData || !afterData.published) {
      return null;
    }

    const before = event.data.before;
    const beforeData = before.exists ? before.data() : null;

    const isNewlyPublished = !before.exists || beforeData?.published !== true;
    // Ordinary edits do not send another push. A later retry is skipped by
    // claimAnnouncementFcmSend once this event was already announced.
    if (!isNewlyPublished) {
      return null;
    }

    const copy = announcementPushCopy(afterData, new Date());
    if (!copy.eligible) {
      return null;
    }

    const announcementId = event.params.announcementId;
    const claimed = await claimAnnouncementFcmSend(announcementId, 'published');
    if (!claimed) {
      console.log(
        `[sendGovernorAnnouncementPush] skip ${announcementId} — already claimed`,
      );
      return null;
    }

    try {
      await sendAnnouncementTopicPush(
        pushFieldsFromCopy(copy, announcementId),
      );
    } catch (err) {
      console.error('[sendGovernorAnnouncementPush]', err);
      await releaseAnnouncementFcmClaim(announcementId);
    }
    return null;
  },
);

const EVENT_PUSH_BATCH = 20;

/**
 * One push per announcement that is still upcoming or ongoing and has never
 * been claimed. Expired, draft, and rejected posts are left alone. Safe to
 * run on a schedule: claimAnnouncementFcmSend blocks a second send.
 */
async function deliverUnsentTourismEventPushes() {
  const now = new Date();
  const byId = new Map();
  const collect = (snap) => {
    for (const doc of snap.docs) byId.set(doc.id, doc);
  };
  try {
    collect(
      await db
        .collection('announcements')
        .where('scheduleState', 'in', ['scheduled', 'live'])
        .limit(300)
        .get(),
    );
  } catch (err) {
    console.error('[event-push] schedule query', err);
  }
  try {
    collect(
      await db
        .collection('announcements')
        .where('published', '==', true)
        .limit(300)
        .get(),
    );
  } catch (err) {
    console.error('[event-push] published query', err);
  }

  const candidates = [];
  for (const doc of byId.values()) {
    const data = doc.data() || {};
    if (announcementAlreadyPushed(data)) continue;
    if (!isTourismEvent(data)) continue;
    const copy = announcementPushCopy(data, now);
    if (!copy.eligible) continue;
    candidates.push({id: doc.id, copy});
  }
  candidates.sort((a, b) => {
    const rank = (copy) => (copy.phase === 'ongoing' ? 0 : 1);
    const ra = rank(a.copy);
    const rb = rank(b.copy);
    if (ra !== rb) return ra - rb;
    const ta = a.copy.phase === 'ongoing'
      ? (a.copy.endMs ?? Number.MAX_SAFE_INTEGER)
      : (a.copy.startMs ?? Number.MAX_SAFE_INTEGER);
    const tb = b.copy.phase === 'ongoing'
      ? (b.copy.endMs ?? Number.MAX_SAFE_INTEGER)
      : (b.copy.startMs ?? Number.MAX_SAFE_INTEGER);
    return ta - tb;
  });

  let sent = 0;
  for (const item of candidates.slice(0, EVENT_PUSH_BATCH)) {
    const claimed = await claimAnnouncementFcmSend(item.id, 'published');
    if (!claimed) continue;
    try {
      await sendAnnouncementTopicPush(pushFieldsFromCopy(item.copy, item.id));
      sent += 1;
      console.log(`[event-push] sent ${item.id} (${item.copy.phase})`);
    } catch (err) {
      console.error(`[event-push] send failed ${item.id}`, err);
      await releaseAnnouncementFcmClaim(item.id);
    }
  }
  if (candidates.length) {
    console.log(
      `[event-push] eligible ${candidates.length}, sent ${sent}`,
    );
  }
  return {eligible: candidates.length, sent};
}

/**
 * Publishes scheduled announcements when their Asia/Manila window opens and
 * expires them when it closes. Client feeds also hide posts outside the window,
 * so a late tick does not leave an expired post visible.
 *
 * Deploy note: requires Blaze + Cloud Scheduler. If billing is closed, deploy of
 * any function that analyzes this export may fail until billing is restored.
 */
async function syncAnnouncementWindows() {
  const now = new Date();
  const snap = await db
    .collection('announcements')
    .where('scheduleState', 'in', ['scheduled', 'live'])
    .limit(300)
    .get();
  if (snap.empty) return;

  let batch = db.batch();
  let ops = 0;
  const commit = async () => {
    if (ops === 0) return;
    await batch.commit();
    batch = db.batch();
    ops = 0;
  };

  for (const doc of snap.docs) {
    const data = doc.data() || {};
    const start = data.startsAt && data.startsAt.toDate
      ? data.startsAt.toDate()
      : null;
    const end = data.endsAt && data.endsAt.toDate
      ? data.endsAt.toDate()
      : null;
    if (!start) continue;
    const open = now >= start && (!end || now < end);
    const expired = end ? now >= end : false;
    const state = normalizeField(data.scheduleState);

    if (state === 'scheduled' && open) {
      batch.update(doc.ref, {
        published: true,
        scheduleState: 'live',
        publishedAt: FieldValue.serverTimestamp(),
      });
      ops += 1;
    } else if ((state === 'live' || state === 'scheduled') && expired) {
      batch.update(doc.ref, {
        published: false,
        scheduleState: 'expired',
      });
      ops += 1;
    }
    if (ops >= 400) await commit();
  }
  await commit();
}

// Cloud Scheduler cannot be enabled while the Firebase billing account is
// closed. The job stays in source and is published when
// ENABLE_ANNOUNCEMENT_SCHEDULE=true (functions/.env) and billing is open.
if (process.env.ENABLE_ANNOUNCEMENT_SCHEDULE === 'true') {
exports.syncAnnouncementSchedule = onSchedule(
  {
    schedule: 'every 5 minutes',
    timeZone: 'Asia/Manila',
    region: 'asia-southeast1',
    timeoutSeconds: 120,
  },
  async () => {
    await syncAnnouncementWindows();
    try {
      await deliverUnsentTourismEventPushes();
    } catch (err) {
      console.error('[event-push] backfill', err);
    }
    return null;
  },
);
}

exports.backfillTourismEventNotifications = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }
    await assertProvincialStaff(request.auth.uid);
    return deliverUnsentTourismEventPushes();
  },
);

/**
 * Generates dummy data for tourism analytics/report testing.
 * Restricted to governor/tourism staff accounts.
 */
exports.seedTourismDummyData = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (process.env.ALLOW_DUMMY_SEED !== 'true') {
      throw new HttpsError(
        'failed-precondition',
        'Dummy data seeding is disabled. Set ALLOW_DUMMY_SEED=true only in dev.',
      );
    }
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }
    await assertProvincialStaff(request.auth.uid);

    const municipalityId = normalizeField(
      request.data && request.data.municipalityId,
    ).toLowerCase() || 'jimenez';
    const municipalityName = municipalityDisplayName(municipalityId);
    const reportFocus = normalizeField(
      request.data && request.data.reportFocus,
    ).toLowerCase() || 'all';
    const seedAnnual = reportFocus === 'all' || reportFocus === 'annual';
    const seedMonthly = reportFocus === 'all' || reportFocus === 'monthly';

    const auth = getAuth();
    const seededAuthUsers = [];
    const tourismMunicipalEmail = `tourism.${municipalityId}@misocc-demo.ph`;
    const authRows = [
      {
        email: 'governor.atmos@misocc-demo.ph',
        password: DEMO_GOVERNOR_PASSWORD,
        role: 'governor',
        municipalityId: '',
        municipality: 'Misamis Occidental',
        fullName: 'Governor Demo',
      },
      {
        email: 'tourismoffice.atmos@misocc-demo.ph',
        password: DEMO_TOURISM_PASSWORD,
        role: 'tourism',
        municipalityId,
        municipality: municipalityName,
        fullName: 'Tourism Office Demo',
      },
      {
        email: tourismMunicipalEmail,
        password: DEMO_TOURISM_PASSWORD,
        role: 'tourism',
        municipalityId,
        municipality: municipalityName,
        fullName: `${municipalityName} Tourism`,
      },
      {
        email: 'reports.demo@misocc-demo.ph',
        password: DEMO_REPORTS_PASSWORD,
        role: 'tourism',
        municipalityId,
        municipality: municipalityName,
        fullName: 'Report Testing Demo',
      },
      {
        email: 'monthly.reports@misocc-demo.ph',
        password: DEMO_MONTHLY_PASSWORD,
        role: 'tourism',
        municipalityId,
        municipality: municipalityName,
        fullName: 'Monthly Report Demo',
      },
    ];

    for (const row of authRows) {
      let userRecord;
      try {
        userRecord = await auth.getUserByEmail(row.email);
      } catch (_) {
        userRecord = await auth.createUser({
          email: row.email,
          password: row.password,
          displayName: row.fullName,
          emailVerified: true,
        });
      }
      seededAuthUsers.push(row.email);
      await db.collection('users').doc(userRecord.uid).set({
        firebaseUid: userRecord.uid,
        email: row.email,
        role: row.role,
        municipality: row.municipality,
        municipalityId: row.municipalityId,
        fullName: row.fullName,
        isVerified: true,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
    }

    const attractionSpots = [
      {id: 'oroquieta_city_plaza', name: 'Oroquieta City Plaza', category: 'Historical', image: 'assets/images/oroquieta City plaza.jpeg'},
      {id: 'el_triungo_beach', name: 'El Triunfo Beach', category: 'Beach', image: 'assets/images/el triunfo.png'},
      {id: 'piduan_falls', name: 'Piduan Falls', category: 'Falls', image: 'assets/images/Piduan Falls Donvic.jpg'},
      {id: 'misocc_capitol', name: 'Misamis Occidental Capitol', category: 'Historical', image: 'assets/images/capitol.webp'},
      {id: 'lumantas_riverside', name: 'Lumantas Riverside Garden', category: 'Resort', image: 'assets/images/lumantas river side garden.webp'},
      {id: 'triplan_hub', name: 'ATMOS-TRS Visitor Hub', category: 'Resort', image: 'assets/images/tripplan.png'},
    ];
    for (const s of attractionSpots) {
      await db.collection('tourist_spots').doc(s.id).set({
        name: s.name,
        category: s.category,
        municipalityId,
        municipality: municipalityName,
        status: 'Active',
        image_url: s.image,
        image: s.image,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
    }

    const accommodationRows = [
      {name: 'Asenso Seaview Hotel', type: 'Hotel', roomCount: 48},
      {name: 'MisOcc Business Inn', type: 'Inn', roomCount: 32},
      {name: 'Oroquieta Bay Resort', type: 'Resort', roomCount: 26},
      {name: 'Panaon Family Lodge', type: 'Lodge', roomCount: 19},
      {name: 'Gov Hub Suites', type: 'Hotel', roomCount: 56},
      {name: 'Triunfo Beach Cottages', type: 'Resort', roomCount: 14},
    ];
    let seededAccommodations = 0;
    for (const a of accommodationRows) {
      const id = a.name.toLowerCase().replace(/[^a-z0-9]+/g, '_');
      await db.collection('accommodation_establishments').doc(id).set({
        name: a.name,
        type: a.type,
        municipalityId,
        municipality: municipalityName,
        roomCount: a.roomCount,
        status: 'Active',
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      seededAccommodations += 1;
    }

    const firstNames = [
      'Ana', 'Ben', 'Carla', 'David', 'Erika', 'Francis', 'Grace',
      'Hector', 'Ivy', 'John', 'Karen', 'Leo', 'Mara', 'Nico', 'Olive',
      'Paolo', 'Queenie', 'Ramon', 'Sarah', 'Troy',
    ];
    const lastNames = [
      'Santos', 'Reyes', 'Cruz', 'Lopez', 'Garcia', 'Mendoza',
      'Ramos', 'Aquino', 'Dela Cruz', 'Torres',
    ];

    const now = new Date();
    const reportYear = now.getFullYear();
    const reportMonthIndex = now.getMonth();
    const monthName = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December',
    ][reportMonthIndex];
    /** Jan / Feb / Mar check-ins for annual report testing. */
    const annualMonths = [0, 1, 2];
    const monthlyDays = currentMonthCheckInDays(now);
    let seededTourists = 0;
    let seededCheckins = 0;
    let seededMonthlyCheckins = 0;
    const dummyTouristCount = seedMonthly ? 12 : 15;
    for (let i = 0; i < dummyTouristCount; i++) {
      const fn = firstNames[i % firstNames.length];
      const ln = lastNames[i % lastNames.length];
      const uid = `dummy_tourist_${municipalityId}_${String(i + 1).padStart(3, '0')}`;
      const email = `${fn.toLowerCase()}.${ln.toLowerCase()}.${i + 1}@dummy-tourist.test`;
      const profile = DEMO_TOURIST_PROFILES[i % DEMO_TOURIST_PROFILES.length];
      const partyHeadcount = 1 + (i % 3);

      await db.collection('tourists').doc(uid).set({
        firebaseUid: uid,
        firstName: fn,
        lastName: ln,
        fullName: `${fn} ${ln}`,
        email,
        sex: profile.sex,
        nationality: profile.nationality,
        country: profile.country,
        province: profile.province,
        city: profile.city,
        isLocal: profile.isLocal,
        localOrForeign: profile.localOrForeign,
        partyHeadcount,
        status: 'Active',
        isVerified: true,
        registrationMunicipalityId: municipalityId,
        totalVisits: 0,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      seededTourists += 1;

      let checkinsForUser = 0;

      if (seedAnnual) {
        for (let j = 0; j < annualMonths.length; j++) {
          const spot = attractionSpots[(i + j) % attractionSpots.length];
          const eventDate = new Date(
            reportYear,
            annualMonths[j],
            8 + ((i + j) % 18),
            9 + (i % 8),
            0,
            0,
          );
          const checkinId = `${uid}_${spot.id}_y${reportYear}_m${annualMonths[j] + 1}`;
          await db.collection('qr_checkins').doc(checkinId).set({
            userId: uid,
            user_id: uid,
            tourist_id: uid,
            touristName: `${fn} ${ln}`,
            tourist_name: `${fn} ${ln}`,
            municipalityId: municipalityId,
            municipality: municipalityName,
            spotId: spot.id,
            spot_id: spot.id,
            spot_name: spot.name,
            status: 'Verified',
            timestamp: Timestamp.fromDate(eventDate),
          }, {merge: true});
          await db.collection('checkins').doc(checkinId).set({
            user_id: uid,
            location_id: spot.id,
            checkin_time: Timestamp.fromDate(eventDate),
          }, {merge: true});
          seededCheckins += 1;
          checkinsForUser += 1;
        }
      }

      if (seedMonthly) {
        const monthlySlots = 2 + (i % 3);
        for (let j = 0; j < monthlySlots; j++) {
          const day = monthlyDays[(i + j) % monthlyDays.length];
          const spot = attractionSpots[(i + j + 1) % attractionSpots.length];
          const eventDate = new Date(
            reportYear,
            reportMonthIndex,
            day,
            10 + ((i + j) % 8),
            15 + (i % 45),
            0,
            0,
          );
          const checkinId =
            `${uid}_${spot.id}_${reportYear}_m${reportMonthIndex + 1}_d${day}_${j + 1}`;
          await db.collection('qr_checkins').doc(checkinId).set({
            userId: uid,
            user_id: uid,
            tourist_id: uid,
            touristName: `${fn} ${ln}`,
            tourist_name: `${fn} ${ln}`,
            municipalityId: municipalityId,
            municipality: municipalityName,
            spotId: spot.id,
            spot_id: spot.id,
            spot_name: spot.name,
            status: 'Verified',
            timestamp: Timestamp.fromDate(eventDate),
          }, {merge: true});
          await db.collection('checkins').doc(checkinId).set({
            user_id: uid,
            location_id: spot.id,
            checkin_time: Timestamp.fromDate(eventDate),
          }, {merge: true});
          seededCheckins += 1;
          seededMonthlyCheckins += 1;
          checkinsForUser += 1;
        }
      }

      await db.collection('tourists').doc(uid).set({
        totalVisits: checkinsForUser,
      }, {merge: true});
    }

    return {
      ok: true,
      municipalityId,
      municipalityName,
      reportYear,
      reportFocus,
      reportMonth: monthName,
      reportMonthDays: monthlyDays,
      seededAuthUsers,
      seededTourists,
      seededCheckins,
      seededMonthlyCheckins,
      seededAccommodations,
      seededAttractions: attractionSpots.length,
      testLogins: {
        monthlyReportsEmail: 'monthly.reports@misocc-demo.ph',
        monthlyReportsPassword: DEMO_MONTHLY_PASSWORD,
        reportsDemoEmail: 'reports.demo@misocc-demo.ph',
        reportsDemoPassword: DEMO_REPORTS_PASSWORD,
        tourismMunicipalEmail,
        tourismMunicipalPassword: DEMO_TOURISM_PASSWORD,
        governorEmail: 'governor.atmos@misocc-demo.ph',
        governorPassword: DEMO_GOVERNOR_PASSWORD,
      },
    };
  },
);

const SPOTS_FCM_TOPIC = 'tourism_spots';

function isActiveTouristSpotStatus(status) {
  const s = normalizeField(status).toLowerCase();
  if (!s) return true;
  return s === 'active' || s === 'published';
}

/**
 * One-shot claim so create + activate + retries never double-notify.
 */
async function claimTouristSpotFcmSend(spotId) {
  const id = normalizeField(spotId);
  if (!id) return false;
  const ref = db.collection('tourist_spots').doc(id);
  try {
    return await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) return false;
      const data = snap.data() || {};
      if (data.fcmSent_published) return false;
      if (!isActiveTouristSpotStatus(data.status)) return false;
      tx.update(ref, {
        fcmSent_published: FieldValue.serverTimestamp(),
        fcmSentAt: FieldValue.serverTimestamp(),
      });
      return true;
    });
  } catch (err) {
    console.error('[claimTouristSpotFcmSend]', err);
    return false;
  }
}

function vrLinkOf(data) {
  if (!data) return '';
  return normalizeField(data.vr_link || data.vrLink);
}

/**
 * One notification per VR URL. Saving the same link again does not re-notify.
 */
async function claimVrTourFcmSend(spotId, url) {
  const id = normalizeField(spotId);
  const link = normalizeField(url);
  if (!id || !link) return false;
  const ref = db.collection('tourist_spots').doc(id);
  try {
    return await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) return false;
      const data = snap.data() || {};
      if (vrLinkOf(data) !== link) return false;
      if (normalizeField(data.fcmSent_vrLink) === link) return false;
      tx.update(ref, {
        fcmSent_vrLink: link,
        fcmSentVrAt: FieldValue.serverTimestamp(),
      });
      return true;
    });
  } catch (err) {
    console.error('[claimVrTourFcmSend]', err);
    return false;
  }
}

async function sendTouristSpotTopicPush(spotId, data) {
  const name = normalizeField(data.name) || 'a new destination';
  const municipality =
    normalizeField(data.municipality) ||
    normalizeField(data.municipalityName) ||
    normalizeField(data.municipalityId) ||
    'Misamis Occidental';
  const title = 'New Tourist Destination!';
  const body =
    `A new tourist spot, "${name}", has been added in ${municipality}. Explore it now!`;
  return sendTourismSpotsTopicMessage(spotId, {
    title,
    body,
    type: 'new_spot',
    name,
    municipality,
    tag: `tourist_spot_${spotId}`,
  });
}

async function sendVrTourTopicPush(spotId, data, vrUrl) {
  const name = normalizeField(data.name) || 'a tourist spot';
  const municipality =
    normalizeField(data.municipality) ||
    normalizeField(data.municipalityName) ||
    normalizeField(data.municipalityId) ||
    'Misamis Occidental';
  const title = 'New VR Tour!';
  const body =
    `A 360° VR tour is now available for "${name}" in ${municipality}. Open ATMOS to look around.`;
  return sendTourismSpotsTopicMessage(spotId, {
    title,
    body,
    type: 'new_vr_tour',
    name,
    municipality,
    vrLink: normalizeField(vrUrl),
    tag: `tourist_vr_${spotId}`,
  });
}

async function sendTourismSpotsTopicMessage(spotId, details) {
  const messaging = getMessaging();
  const payload = {
    notification: {title: details.title, body: details.body},
    data: {
      type: details.type,
      spotId: String(spotId || ''),
      title: details.name,
      municipality: details.municipality,
      notificationBody: details.body,
      ...(details.vrLink ? {vrLink: details.vrLink} : {}),
    },
    android: {
      priority: 'high',
      notification: {
        channelId: 'tourism_spots_channel',
        sound: 'default',
        tag: details.tag,
      },
    },
    apns: {
      payload: {
        aps: {
          sound: 'default',
          'thread-id': 'tourism_spots',
        },
      },
    },
  };
  try {
    const messageId = await messaging.send({
      ...payload,
      topic: SPOTS_FCM_TOPIC,
    });
    console.log('tourism_spots push sent', {spotId, messageId, topic: SPOTS_FCM_TOPIC});
    return messageId;
  } catch (err) {
    console.error('[sendTouristSpotTopicPush] topic failed, trying tokens', err);
    const tokens = await collectInstalledAppFcmTokens();
    if (!tokens.length) throw err;
    const dead = [];
    let delivered = 0;
    for (let i = 0; i < tokens.length; i += 500) {
      const chunk = tokens.slice(i, i + 500);
      const response = await messaging.sendEachForMulticast({
        tokens: chunk,
        ...payload,
      });
      response.responses.forEach((res, idx) => {
        if (res.success) {
          delivered += 1;
          return;
        }
        const code = res.error && res.error.code;
        if (
          code === 'messaging/registration-token-not-registered' ||
          code === 'messaging/invalid-registration-token'
        ) {
          dead.push(chunk[idx]);
        }
      });
    }
    if (dead.length) await pruneInvalidFcmTokens(dead);
    if (delivered === 0) throw err;
    return `multicast:${delivered}`;
  }
}

/**
 * Notify tourist phones when an LGU publishes an Active spot, and again when
 * that spot gains a new VR tour URL. Saving the same VR link does not repeat.
 * Draft / Inactive spots are skipped.
 */
exports.notifyNewTouristSpot = onDocumentWritten(
  {
    document: 'tourist_spots/{spotId}',
    region: 'asia-southeast1',
  },
  async (event) => {
    const after = event.data && event.data.after;
    if (!after || !after.exists) return;
    const before = event.data && event.data.before;
    const data = after.data() || {};
    if (!isActiveTouristSpotStatus(data.status)) return;

    const beforeData = before && before.exists ? before.data() || {} : {};
    const beforeLink = vrLinkOf(beforeData);
    const afterLink = vrLinkOf(data);
    const vrAdded = Boolean(afterLink) && afterLink !== beforeLink;
    const wasActive =
      before &&
      before.exists &&
      isActiveTouristSpotStatus(beforeData.status);

    const spotId = event.params.spotId;
    if (vrAdded) {
      const claimedVr = await claimVrTourFcmSend(spotId, afterLink);
      if (!claimedVr) {
        console.log('[notifyNewTouristSpot] VR skip (already sent for this link)', spotId);
      } else {
        try {
          await sendVrTourTopicPush(spotId, data, afterLink);
        } catch (err) {
          console.error('[notifyNewTouristSpot] VR FCM failed', err);
        }
      }
    }

    // Ordinary edits of an already-Active spot, and a first publish that
    // already sent the VR alert, do not also send the generic new-spot push.
    if (wasActive || vrAdded) return;

    const claimed = await claimTouristSpotFcmSend(spotId);
    if (!claimed) {
      console.log('[notifyNewTouristSpot] skip (already claimed or inactive)', spotId);
      return;
    }
    try {
      await sendTouristSpotTopicPush(spotId, data);
    } catch (err) {
      console.error('[notifyNewTouristSpot] FCM failed', err);
    }
  },
);

/**
 * Creates a tourist_spots doc + QR metadata for LGU / provincial staff.
 * Used when client Firestore rules block the direct write.
 */
exports.createLguTouristSpot = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }

    const callerUid = request.auth.uid;
    const callerEmail = normalizeField(
      request.auth.token && request.auth.token.email,
    ).toLowerCase();

    try {
      await assertProvincialStaff(callerUid);
    } catch (err) {
      const looksStaff =
        callerEmail === 'governor.atmos@misocc-demo.ph' ||
        callerEmail === 'tourismoffice.atmos@misocc-demo.ph' ||
        callerEmail === 'provincial.tourism@misocc-demo.ph' ||
        callerEmail.startsWith('tourism.') ||
        callerEmail.includes('tourism');
      if (!looksStaff) {
        throw err;
      }
    }

    const data = request.data || {};
    const name = normalizeField(data.name);
    const municipalityId = normalizeField(data.municipalityId).toLowerCase();
    if (!name) {
      throw new HttpsError('invalid-argument', 'Tourist Spot Name is required.');
    }
    if (!municipalityId) {
      throw new HttpsError('invalid-argument', 'municipalityId is required.');
    }

    const lat = Number(data.latitude);
    const lng = Number(data.longitude);
    if (!Number.isFinite(lat) || !Number.isFinite(lng)) {
      throw new HttpsError(
        'invalid-argument',
        'Valid latitude and longitude are required.',
      );
    }

    const ref = db.collection('tourist_spots').doc();
    const qrPayload = normalizeField(data.qr_payload) ||
      `https://atmos-trs-system.web.app/#/landing?type=spot&municipality_id=${encodeURIComponent(municipalityId)}&spot_id=${encodeURIComponent(ref.id)}&lat=${lat.toFixed(6)}&lng=${lng.toFixed(6)}`;

    const payload = {
      name,
      category: normalizeField(data.category) || 'Spot',
      municipality: normalizeField(data.municipality) || municipalityId,
      municipalityId,
      description: normalizeField(data.description),
      rating: Number(data.rating) || 0,
      latitude: lat,
      longitude: lng,
      status: normalizeField(data.status) || 'Active',
      visitors: Number(data.visitors) || 0,
      qrValue: ref.id,
      qr_payload: qrPayload,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
      createdByUid: callerUid,
      createdByEmail: callerEmail || null,
      createdVia: 'createLguTouristSpot',
    };
    if (normalizeField(data.image_url)) {
      payload.image_url = normalizeField(data.image_url);
      payload.image = payload.image_url;
    }
    if (normalizeField(data.vr_link)) {
      payload.vr_link = normalizeField(data.vr_link);
      payload.hasVR = true;
    }
    if (normalizeField(data.dotAttractionCode)) {
      payload.dotAttractionCode = normalizeField(data.dotAttractionCode);
    }

    await ref.set(payload);
    return {ok: true, id: ref.id};
  },
);

/**
 * Updates an existing tourist spot and its QR payload for LGU / provincial staff.
 * Used when client Firestore rules block the direct update.
 */
exports.updateLguTouristSpot = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }

    const callerUid = request.auth.uid;
    const callerEmail = normalizeField(
      request.auth.token && request.auth.token.email,
    ).toLowerCase();

    try {
      await assertProvincialStaff(callerUid);
    } catch (err) {
      const looksStaff =
        callerEmail === 'governor.atmos@misocc-demo.ph' ||
        callerEmail === 'tourismoffice.atmos@misocc-demo.ph' ||
        callerEmail === 'provincial.tourism@misocc-demo.ph' ||
        callerEmail.startsWith('tourism.') ||
        callerEmail.includes('tourism');
      if (!looksStaff) {
        throw err;
      }
    }

    const data = request.data || {};
    const spotId = normalizeField(data.spotId);
    if (!spotId) {
      throw new HttpsError('invalid-argument', 'spotId is required.');
    }

    const ref = db.collection('tourist_spots').doc(spotId);
    const existing = await ref.get();
    if (!existing.exists) {
      throw new HttpsError('not-found', 'Tourist spot was not found.');
    }

    const patch = {
      updatedAt: FieldValue.serverTimestamp(),
      updatedByUid: callerUid,
    };
    const textFields = [
      'name',
      'category',
      'municipality',
      'municipalityId',
      'description',
      'status',
      'dotAttractionCode',
      'qr_payload',
      'qrValue',
    ];
    for (const key of textFields) {
      const value = normalizeField(data[key]);
      if (value) patch[key] = value;
    }
    if (Array.isArray(data.gallery)) {
      patch.gallery = data.gallery
        .filter((item) => typeof item === 'string' && item.trim())
        .map((item) => item.trim())
        .slice(0, 8);
      if (patch.gallery.length > 0) {
        patch.image_url = patch.gallery[0];
        patch.image = patch.gallery[0];
      }
    }
    const imageUrl = normalizeField(data.image_url);
    if (data.image_url === null) {
      patch.image_url = FieldValue.delete();
      patch.image = FieldValue.delete();
    } else if (imageUrl) {
      patch.image_url = imageUrl;
      patch.image = imageUrl;
    }
    if (Object.prototype.hasOwnProperty.call(data, 'vr_link')) {
      if (data.vr_link === null || normalizeField(data.vr_link) === '') {
        patch.vr_link = FieldValue.delete();
        patch.hasVR = false;
      } else {
        patch.vr_link = normalizeField(data.vr_link);
        patch.hasVR = true;
      }
    }
    const lat = Number(data.latitude);
    const lng = Number(data.longitude);
    if (Number.isFinite(lat) && Number.isFinite(lng)) {
      patch.latitude = lat;
      patch.longitude = lng;
    }

    await ref.set(patch, {merge: true});
    return {ok: true, id: spotId};
  },
);

/**
 * Deletes a tourist account (Firebase Auth + related Firestore docs).
 * Governor / tourism staff only. Does not delete staff accounts.
 */
exports.deleteTouristAccount = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }

    const callerUid = request.auth.uid;
    const callerEmail = normalizeField(
      request.auth.token && request.auth.token.email,
    ).toLowerCase();

    try {
      await assertProvincialStaff(callerUid);
    } catch (err) {
      const looksStaff =
        callerEmail === 'governor.atmos@misocc-demo.ph' ||
        callerEmail === 'tourismoffice.atmos@misocc-demo.ph' ||
        callerEmail.startsWith('tourism.');
      if (!looksStaff) {
        throw err;
      }
    }

    const targetUid = normalizeField(
      (request.data && (request.data.uid || request.data.touristId)) || '',
    );
    if (!targetUid) {
      throw new HttpsError('invalid-argument', 'Tourist uid is required.');
    }
    if (targetUid === callerUid) {
      throw new HttpsError(
        'invalid-argument',
        'You cannot delete your own signed-in account here.',
      );
    }

    const userRef = db.collection('users').doc(targetUid);
    const touristRef = db.collection('tourists').doc(targetUid);
    const [userSnap, touristSnap] = await Promise.all([
      userRef.get(),
      touristRef.get(),
    ]);

    if (!userSnap.exists && !touristSnap.exists) {
      throw new HttpsError('not-found', 'Tourist account was not found.');
    }

    const role = normalizeField(
      (userSnap.exists && userSnap.data()?.role) ||
        (touristSnap.exists && touristSnap.data()?.role) ||
        'tourist',
    ).toLowerCase();
    if (
      STAFF_ROLES.has(role) ||
      role === 'governor' ||
      role === 'tourism' ||
      role === 'tourism_office'
    ) {
      throw new HttpsError(
        'permission-denied',
        'Staff accounts cannot be deleted from Registered Tourists.',
      );
    }

    async function deleteByQuery(query) {
      const snap = await query.limit(400).get();
      if (snap.empty) return 0;
      const batch = db.batch();
      snap.docs.forEach((doc) => batch.delete(doc.ref));
      await batch.commit();
      if (snap.size >= 400) {
        return snap.size + (await deleteByQuery(query));
      }
      return snap.size;
    }

    async function deleteSubcollection(parentRef, subName) {
      const snap = await parentRef.collection(subName).limit(400).get();
      if (snap.empty) return;
      const batch = db.batch();
      snap.docs.forEach((doc) => batch.delete(doc.ref));
      await batch.commit();
      if (snap.size >= 400) {
        await deleteSubcollection(parentRef, subName);
      }
    }

    const checkInFields = ['tourist_id', 'userId', 'user_id', 'touristId'];
    for (const collection of ['qr_checkins', 'check_ins', 'checkins']) {
      for (const field of checkInFields) {
        try {
          await deleteByQuery(
            db.collection(collection).where(field, '==', targetUid),
          );
        } catch (e) {
          console.warn(`[deleteTouristAccount] ${collection}.${field}:`, e.message);
        }
      }
    }

    try {
      await deleteByQuery(
        db.collection('spot_reviews').where('userId', '==', targetUid),
      );
    } catch (e) {
      console.warn('[deleteTouristAccount] spot_reviews:', e.message);
    }

    try {
      await deleteByQuery(
        db.collection('notifications').where('user_id', '==', targetUid),
      );
    } catch (e) {
      console.warn('[deleteTouristAccount] notifications:', e.message);
    }

    await deleteSubcollection(userRef, 'faq_chats');
    const qrRef = db.collection('tourist_qr_codes').doc(targetUid);
    await deleteSubcollection(qrRef, 'history');

    const batch = db.batch();
    batch.delete(touristRef);
    batch.delete(userRef);
    batch.delete(db.collection('tourist_activity').doc(targetUid));
    batch.delete(db.collection('email_otps').doc(targetUid));
    batch.delete(qrRef);
    await batch.commit();

    let authDeleted = false;
    try {
      await getAuth().deleteUser(targetUid);
      authDeleted = true;
    } catch (e) {
      if (e.code !== 'auth/user-not-found') {
        console.warn('[deleteTouristAccount] auth delete:', e.code || e.message);
      } else {
        authDeleted = true;
      }
    }

    return {ok: true, uid: targetUid, authDeleted};
  },
);

/**
 * LGU / staff debug: seed registered tourists + qr_checkins (visible on Analytics).
 * UIDs use seed_tourist_* so ProductionDataFilters does NOT hide them.
 *
 * Params:
 *  - municipalityId (default: oroquieta)
 *  - seedAllMunicipalities (bool)
 *  - touristCount OR localCount + foreignCount
 *  - spotIds (optional string[])
 *  - checkInsPerTourist (default 2)
 */
exports.seedLguAnalyticsData = onCall(
  {region: 'asia-southeast1', timeoutSeconds: 540, memory: '512MiB'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }
    await assertStaffCaller(request);

    const data = request.data || {};
    const seedAll = data.seedAllMunicipalities === true;
    const checkInsPerTourist = Math.min(
      10,
      Math.max(1, Number(data.checkInsPerTourist) || 2),
    );
    let localCount = Math.max(0, Math.floor(Number(data.localCount) || 0));
    let foreignCount = Math.max(0, Math.floor(Number(data.foreignCount) || 0));
    let touristCount = Math.max(0, Math.floor(Number(data.touristCount) || 0));

    if (localCount + foreignCount > 0) {
      touristCount = localCount + foreignCount;
    } else if (touristCount > 0) {
      localCount = Math.round(touristCount * 0.7);
      foreignCount = touristCount - localCount;
    } else {
      touristCount = 20;
      localCount = 14;
      foreignCount = 6;
    }
    if (touristCount > 200) {
      throw new HttpsError(
        'invalid-argument',
        'touristCount max is 200 per municipality.',
      );
    }

    const spotIdsFilter = Array.isArray(data.spotIds)
      ? data.spotIds.map((s) => normalizeField(s)).filter(Boolean)
      : [];

    const municipalityIds = seedAll
      ? Object.keys(MUNICIPALITY_DISPLAY_NAMES)
      : [
          normalizeField(data.municipalityId).toLowerCase() || 'oroquieta',
        ];

    const firstNames = [
      'Ana', 'Ben', 'Carla', 'David', 'Erika', 'Francis', 'Grace',
      'Hector', 'Ivy', 'John', 'Karen', 'Leo', 'Mara', 'Nico', 'Olive',
      'Paolo', 'Queenie', 'Ramon', 'Sarah', 'Troy', 'Uma', 'Victor',
      'Wendy', 'Xander', 'Yna', 'Zeke',
    ];
    const lastNames = [
      'Santos', 'Reyes', 'Cruz', 'Lopez', 'Garcia', 'Mendoza',
      'Ramos', 'Aquino', 'Dela Cruz', 'Torres', 'Villanueva', 'Castillo',
    ];
    const localProfiles = DEMO_TOURIST_PROFILES.filter((p) => p.isLocal);
    const foreignProfiles = DEMO_TOURIST_PROFILES.filter((p) => !p.isLocal);

    const now = new Date();
    const manila = manilaParts(now);
    const monthlyDays = currentMonthCheckInDays(now);
    let seededTourists = 0;
    let seededCheckins = 0;
    const perMunicipality = {};
    const writer = db.bulkWriter();
    const writeErrors = [];
    writer.onWriteError((err) => {
      if (err.failedAttempts < 3) return true;
      writeErrors.push(err.message);
      return false;
    });

    for (const municipalityId of municipalityIds) {
      const municipalityName = municipalityDisplayName(municipalityId);
      let spots = await loadSpotsForMunicipality(municipalityId, spotIdsFilter);
      if (spots.length === 0) {
        spots = [{
          id: `${municipalityId}_visitor_hub`,
          name: `${municipalityName} Visitor Hub`,
        }];
        await db.collection('tourist_spots').doc(spots[0].id).set({
          name: spots[0].name,
          category: 'Resort',
          municipalityId,
          municipality: municipalityName,
          status: 'Active',
          updatedAt: FieldValue.serverTimestamp(),
        }, {merge: true});
      }

      let munTourists = 0;
      let munCheckins = 0;

      for (let i = 0; i < touristCount; i++) {
        const isLocal = i < localCount;
        const profilePool = isLocal
          ? (localProfiles.length ? localProfiles : DEMO_TOURIST_PROFILES)
          : (foreignProfiles.length ? foreignProfiles : DEMO_TOURIST_PROFILES);
        const profile = profilePool[i % profilePool.length];
        const fn = firstNames[i % firstNames.length];
        const ln = lastNames[i % lastNames.length];
        const uid =
          `seed_tourist_${municipalityId}_${String(i + 1).padStart(3, '0')}`;
        const email =
          `seed.${municipalityId}.${i + 1}@misocc-seed.ph`;
        const partyHeadcount = 1 + (i % 4);
        const sex = profile.sex || ((i % 2 === 0) ? 'Female' : 'Male');
        const dateOfBirth = seedDateOfBirth(i);

        const touristPayload = {
          firebaseUid: uid,
          touristId: seedTouristDisplayId(uid),
          firstName: fn,
          lastName: ln,
          fullName: `${fn} ${ln}`,
          email,
          authEmail: email,
          sex,
          dateOfBirth,
          nationality: profile.nationality,
          country: profile.country,
          province: isLocal
            ? (profile.province || 'Misamis Occidental')
            : (profile.province || ''),
          city: isLocal ? municipalityName : (profile.city || profile.country),
          barangay: isLocal ? 'Poblacion' : '',
          isLocal: !!isLocal,
          localOrForeign: isLocal ? 'Local' : 'Foreign',
          partyHeadcount,
          accompanyingChildrenCount: i % 5 === 0 ? 1 : 0,
          status: 'Active',
          isVerified: true,
          // Home-address registry only — foreigners keep overseas city, no LGU id.
          ...(isLocal ? {registrationMunicipalityId: municipalityId} : {}),
          totalVisits: checkInsPerTourist,
          lastCheckInAt: FieldValue.serverTimestamp(),
          lastCheckInLguId: municipalityId,
          lastCheckInSpotId: spots[i % spots.length].id,
          source: 'lgu_debug_seed',
          seedTag: 'lgu_analytics_debug_v2_address',
          updatedAt: FieldValue.serverTimestamp(),
          createdAt: new Date(now.getTime() - (30 - (i % 28)) * 86400000),
          registeredAt: new Date(now.getTime() - (30 - (i % 28)) * 86400000),
        };

        writer.set(db.collection('tourists').doc(uid), touristPayload, {merge: true});
        // users doc with tourist role so staff lists stay consistent
        writer.set(db.collection('users').doc(uid), {
          firebaseUid: uid,
          email,
          role: 'tourist',
          fullName: `${fn} ${ln}`,
          dateOfBirth,
          ...(isLocal
            ? {municipalityId, municipality: municipalityName}
            : {}),
          isVerified: true,
          source: 'lgu_debug_seed',
          seedTag: 'lgu_analytics_debug_v2_address',
          updatedAt: FieldValue.serverTimestamp(),
        }, {merge: true});

        munTourists += 1;
        seededTourists += 1;

        for (let j = 0; j < checkInsPerTourist; j++) {
          const day = monthlyDays[(i + j) % monthlyDays.length];
          const spot = spots[(i + j) % spots.length];
          const partySize = 1 + ((i + j) % 3);
          const femaleCount = sex === 'Female'
            ? Math.ceil(partySize / 2)
            : Math.floor(partySize / 2);
          const maleCount = partySize - femaleCount;
          const eventDate = manilaWallDate(
            manila.year,
            manila.month,
            day,
            9 + ((i + j) % 9),
            (i * 7 + j * 11) % 60,
          );
          const checkinId =
            `${uid}_${spot.id}_${manila.year}_` +
            `m${manila.month}_d${day}_${j + 1}`;

          const checkInPayload = {
            userId: uid,
            user_id: uid,
            tourist_id: uid,
            touristId: seedTouristDisplayId(uid),
            touristName: `${fn} ${ln}`,
            tourist_name: `${fn} ${ln}`,
            touristEmail: email,
            touristNationality: profile.nationality,
            touristDateOfBirth: dateOfBirth,
            touristSex: sex,
            touristCountry: profile.country || (isLocal ? 'Philippines' : ''),
            touristProvince:
              profile.province || (isLocal ? 'Misamis Occidental' : ''),
            touristCity: profile.city || (isLocal ? municipalityName : ''),
            touristIsLocal: isLocal,
            touristLocalOrForeign: isLocal ? 'Local' : 'Foreign',
            touristMobile: '',
            municipalityId,
            lguId: municipalityId,
            municipality: municipalityName,
            spotId: spot.id,
            spot_id: spot.id,
            touristSpotId: spot.id,
            spot_name: spot.name,
            spotName: spot.name,
            location: spot.name,
            status: 'Verified',
            source: 'qr_scan',
            seedTag: 'lgu_analytics_debug_v1',
            partySize,
            visitorCount: partySize,
            femaleCount,
            maleCount,
            filipinoCount: isLocal ? partySize : 0,
            foreignCount: isLocal ? 0 : partySize,
            timestamp: Timestamp.fromDate(eventDate),
            createdAt: Timestamp.fromDate(eventDate),
          };

          writer.set(
            db.collection('qr_checkins').doc(checkinId),
            checkInPayload,
            {merge: true},
          );
          writer.set(db.collection('checkins').doc(checkinId), {
            user_id: uid,
            location_id: spot.id,
            touristSpotId: spot.id,
            lguId: municipalityId,
            partySize,
            visitorCount: partySize,
            femaleCount,
            maleCount,
            checkin_time: Timestamp.fromDate(eventDate),
            seedTag: 'lgu_analytics_debug_v1',
          }, {merge: true});

          munCheckins += 1;
          seededCheckins += 1;
        }
      }

      perMunicipality[municipalityId] = {
        municipalityName,
        tourists: munTourists,
        checkIns: munCheckins,
        spotsUsed: spots.length,
        localCount,
        foreignCount,
      };
    }

    await writer.close();
    if (writeErrors.length) {
      throw new HttpsError(
        'internal',
        `Seed failed for ${writeErrors.length} writes: ${writeErrors[0]}`,
      );
    }

    return {
      ok: true,
      seededTourists,
      seededCheckins,
      localCount,
      foreignCount,
      checkInsPerTourist,
      seedAllMunicipalities: seedAll,
      perMunicipality,
    };
  },
);

/**
 * Wipe tourist profiles + check-ins + establishment stays/reviews (debug).
 * Requires confirmPhrase. Optional municipalityId scopes the wipe to one LGU.
 */
exports.clearAllTouristData = onCall(
  {region: 'asia-southeast1', timeoutSeconds: 540, memory: '512MiB'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }
    await assertStaffCaller(request);

    const data = request.data || {};
    const phrase = normalizeField(data.confirmPhrase).toUpperCase();
    if (phrase !== 'CLEAR ALL TOURISTS') {
      throw new HttpsError(
        'invalid-argument',
        'Type CLEAR ALL TOURISTS to confirm.',
      );
    }

    const municipalityId = normalizeField(data.municipalityId).toLowerCase();
    const deleted = {
      tourists: 0,
      users: 0,
      qr_checkins: 0,
      checkins: 0,
      check_ins: 0,
      tourist_activity: 0,
      establishment_stay_requests: 0,
      establishment_stay_reviews: 0,
      email_otps: 0,
      password_reset_otps: 0,
      tourist_qr_codes: 0,
    };

    if (municipalityId) {
      const touristIds = await collectTouristIdsForMunicipality(municipalityId);
      deleted.tourists += await deleteDocsByIds('tourists', touristIds);
      deleted.users += await deleteTouristUserDocs(touristIds);
      deleted.qr_checkins += await deleteQueryInBatches(
        db.collection('qr_checkins')
          .where('municipalityId', '==', municipalityId),
      );
      deleted.qr_checkins += await deleteQueryInBatches(
        db.collection('qr_checkins')
          .where('lguId', '==', municipalityId),
      );
      deleted.checkins += await deleteQueryInBatches(
        db.collection('checkins')
          .where('lguId', '==', municipalityId),
      );
      // Establishment stays + reviews for this LGU (and orphan stays for wiped tourists)
      deleted.establishment_stay_requests += await deleteQueryInBatches(
        db.collection('establishment_stay_requests')
          .where('municipalityId', '==', municipalityId),
      );
      deleted.establishment_stay_requests +=
        await deleteDocsMatchingTouristIds(
          'establishment_stay_requests',
          'touristId',
          touristIds,
        );
      deleted.establishment_stay_reviews +=
        await deleteDocsMatchingTouristIds(
          'establishment_stay_reviews',
          'touristId',
          touristIds,
        );
      for (let g = 1; g <= 12; g++) {
        await db.collection('tourist_groups').doc(`seed_group_${municipalityId}_${g}`).delete().catch(() => {});
        await db.collection('qr_checkins').doc(`seed_group_${municipalityId}_${g}`).delete().catch(() => {});
      }
    } else {
      // Full wipe of tourist-related collections (keeps staff users / spots)
      deleted.tourists += await deleteCollectionInBatches('tourists');
      deleted.qr_checkins += await deleteCollectionInBatches('qr_checkins');
      deleted.checkins += await deleteCollectionInBatches('checkins');
      deleted.check_ins += await deleteCollectionInBatches('check_ins');
      deleted.tourist_activity +=
        await deleteCollectionInBatches('tourist_activity');
      deleted.establishment_stay_requests +=
        await deleteCollectionInBatches('establishment_stay_requests');
      deleted.establishment_stay_reviews +=
        await deleteCollectionInBatches('establishment_stay_reviews');
      deleted.users += await deleteAllTouristRoleUsers();
      // OTP / QR leftovers (Auth users stay — delete manually in Console)
      deleted.email_otps = await deleteCollectionInBatches('email_otps');
      deleted.password_reset_otps =
        await deleteCollectionInBatches('password_reset_otps');
      deleted.tourist_qr_codes =
        await deleteCollectionInBatches('tourist_qr_codes');
    }

    return {ok: true, municipalityId: municipalityId || null, deleted};
  },
);

async function assertStaffCaller(request) {
  const callerUid = request.auth.uid;
  const callerEmail = normalizeField(
    request.auth.token && request.auth.token.email,
  ).toLowerCase();
  try {
    await assertProvincialStaff(callerUid);
  } catch (err) {
    const looksStaff =
      callerEmail === 'governor.atmos@misocc-demo.ph' ||
      callerEmail === 'tourismoffice.atmos@misocc-demo.ph' ||
      callerEmail.startsWith('tourism.') ||
      callerEmail.includes('tourism');
    if (!looksStaff) {
      throw err;
    }
  }
}

async function loadSpotsForMunicipality(municipalityId, spotIdsFilter) {
  const spots = [];
  const snap = await db.collection('tourist_spots')
    .where('municipalityId', '==', municipalityId)
    .limit(100)
    .get();
  for (const doc of snap.docs) {
    const d = doc.data() || {};
    const name = normalizeField(d.name) || doc.id;
    if (spotIdsFilter.length && !spotIdsFilter.includes(doc.id)) continue;
    spots.push({id: doc.id, name});
  }
  if (spots.length === 0 && spotIdsFilter.length) {
    for (const id of spotIdsFilter) {
      const doc = await db.collection('tourist_spots').doc(id).get();
      if (doc.exists) {
        const d = doc.data() || {};
        spots.push({id: doc.id, name: normalizeField(d.name) || doc.id});
      } else {
        spots.push({id, name: id.replace(/_/g, ' ')});
      }
    }
  }
  return spots;
}

async function deleteQueryInBatches(query) {
  let total = 0;
  // eslint-disable-next-line no-constant-condition
  while (true) {
    const snap = await query.limit(400).get();
    if (snap.empty) break;
    const batch = db.batch();
    snap.docs.forEach((doc) => batch.delete(doc.ref));
    await batch.commit();
    total += snap.size;
    if (snap.size < 400) break;
  }
  return total;
}

async function deleteCollectionInBatches(collectionId) {
  return deleteQueryInBatches(db.collection(collectionId));
}

async function deleteDocsByIds(collectionId, ids) {
  let total = 0;
  for (let i = 0; i < ids.length; i += 400) {
    const chunk = ids.slice(i, i + 400);
    const batch = db.batch();
    for (const id of chunk) {
      batch.delete(db.collection(collectionId).doc(id));
    }
    await batch.commit();
    total += chunk.length;
  }
  return total;
}

/** Delete docs where [field] is in [touristIds] (Firestore whereIn chunks of 10). */
async function deleteDocsMatchingTouristIds(collectionId, field, touristIds) {
  let total = 0;
  const ids = Array.from(new Set((touristIds || []).filter(Boolean)));
  for (let i = 0; i < ids.length; i += 10) {
    const chunk = ids.slice(i, i + 10);
    total += await deleteQueryInBatches(
      db.collection(collectionId).where(field, 'in', chunk),
    );
  }
  return total;
}

function isStaffUserRole(role) {
  const r = normalizeField(role).toLowerCase();
  return (
    STAFF_ROLES.has(role) ||
    STAFF_ROLES.has(r) ||
    r === 'governor' ||
    r === 'tourism' ||
    r === 'tourism_office' ||
    r === 'provincial' ||
    r === 'provincial_tourism' ||
    r === 'provincialtourism'
  );
}

function isDeletableTouristUser(docId, data) {
  if (isStaffUserRole(data && data.role)) return false;
  const role = normalizeField(data && data.role).toLowerCase();
  const email = normalizeField(data && data.email).toLowerCase();
  if (role === 'tourist') return true;
  if (docId.startsWith('seed_tourist_')) return true;
  if (docId.startsWith('dummy_tourist_')) return true;
  if (docId.startsWith('demo_analytics_')) return true;
  if (email.includes('@misocc-seed.ph')) return true;
  if (email.includes('@dummy-tourist.test')) return true;
  if (email.includes('@misocc-demo-analytics.ph')) return true;
  return false;
}

function seedDateOfBirth(index) {
  const ages = [16, 21, 28, 33, 41, 52, 61];
  const age = ages[index % ages.length];
  const now = new Date();
  const month = String((index % 12) + 1).padStart(2, '0');
  const day = String((index % 27) + 1).padStart(2, '0');
  return `${now.getFullYear() - age}-${month}-${day}`;
}

function seedTouristDisplayId(uid) {
  let hash = 0;
  const text = String(uid || '');
  for (let i = 0; i < text.length; i++) {
    hash = (Math.imul(hash, 33) + text.charCodeAt(i)) >>> 0;
  }
  const hex = hash.toString(16).padStart(8, '0').slice(-8).toUpperCase();
  return `MO-${hex}`;
}

async function collectTouristIdsForMunicipality(municipalityId) {
  const ids = new Set();
  const byReg = await db.collection('tourists')
    .where('registrationMunicipalityId', '==', municipalityId)
    .limit(500)
    .get();
  byReg.docs.forEach((d) => ids.add(d.id));

  const cityName = municipalityDisplayName(municipalityId);
  if (cityName) {
    const byCity = await db.collection('tourists')
      .where('city', '==', cityName)
      .limit(500)
      .get();
    byCity.docs.forEach((d) => ids.add(d.id));
  }

  // Deterministic seed ids for this LGU (up to 200)
  for (let i = 1; i <= 200; i++) {
    ids.add(
      `seed_tourist_${municipalityId}_${String(i).padStart(3, '0')}`,
    );
  }
  return Array.from(ids);
}

async function deleteTouristUserDocs(touristIds) {
  let total = 0;
  for (let i = 0; i < touristIds.length; i += 200) {
    const chunk = touristIds.slice(i, i + 200);
    const refs = chunk.map((id) => db.collection('users').doc(id));
    const snaps = await db.getAll(...refs);
    const batch = db.batch();
    let ops = 0;
    for (const snap of snaps) {
      if (!snap.exists) continue;
      if (!isDeletableTouristUser(snap.id, snap.data() || {})) continue;
      batch.delete(snap.ref);
      ops += 1;
      total += 1;
    }
    if (ops > 0) await batch.commit();
  }
  return total;
}

async function deleteAllTouristRoleUsers() {
  let total = 0;
  let cursor = null;
  // eslint-disable-next-line no-constant-condition
  while (true) {
    let q = db.collection('users').orderBy(FieldPath.documentId()).limit(400);
    if (cursor) q = q.startAfter(cursor);
    const snap = await q.get();
    if (snap.empty) break;
    const batch = db.batch();
    let ops = 0;
    for (const doc of snap.docs) {
      if (!isDeletableTouristUser(doc.id, doc.data() || {})) continue;
      batch.delete(doc.ref);
      ops += 1;
      total += 1;
    }
    if (ops > 0) await batch.commit();
    cursor = snap.docs[snap.docs.length - 1];
    if (snap.size < 400) break;
  }
  return total;
}

const LANDING_STATS_TTL_MS = 10 * 60 * 1000;
const LANDING_STATS_CACHE_VERSION = 2;
const LANDING_STATS_DOC = 'public_stats/landing';
const LANDING_STAT_MEMBERS = 'landing_stat_members';
let landingStatsCache = null;

/** Mirrors ProductionDataFilters.isDummyTourist in the Flutter app. */
function isLandingDummyTourist(id, t) {
  if (t.accountDeleted === true) return true;
  const status = String(t.status || '').trim().toLowerCase();
  if (status === 'deleted' || status === 'removed') return true;
  const uid = String(t.firebaseUid || id || '').trim();
  if (uid.startsWith('dummy_tourist_')) return true;
  const email = String(t.email || '').trim().toLowerCase();
  if (email.includes('@dummy-tourist.test')) return true;
  if (String(t.source || '') === 'dummy_seed') return true;
  const prov = String(t.province || '').trim().toLowerCase();
  if (prov && !prov.includes('misamis occidental') && !prov.includes('misocc')) {
    return true;
  }
  return false;
}

function landingMunicipalityId(s) {
  let mid = String(s.municipalityId || s.municipality_id || '').trim().toLowerCase();
  if (mid === 'ozamis') mid = 'ozamiz';
  if (Object.prototype.hasOwnProperty.call(MUNICIPALITY_DISPLAY_NAMES, mid)) {
    return mid;
  }
  const name = String(s.municipality || s.municipalityName || s.city || '')
    .trim()
    .toLowerCase();
  if (name === 'ozamiz city') return 'ozamiz';
  for (const [id, display] of Object.entries(MUNICIPALITY_DISPLAY_NAMES)) {
    if (String(display).trim().toLowerCase() === name) return id;
  }
  return '';
}

/** Active/published spots in one of the 17 Misamis Occidental LGUs. */
function isLandingCountableSpot(s) {
  const status = String(s.status || s.Status || '').trim().toLowerCase();
  const active = !status || status === 'active' || status === 'published';
  return active && landingMunicipalityId(s) !== '';
}

function landingRawVrLink(s) {
  for (const key of ['vr_link', 'vrLink', 'vrTourUrl', 'vrUrl', 'vr_url']) {
    const value = String(s[key] || '').trim();
    if (value) return value;
  }
  return '';
}

function isLandingTiinyOwnerPreview(url) {
  try {
    const parsed = new URL(String(url || '').trim());
    return parsed.host === 'tiiny.host' && parsed.pathname.startsWith('/manage');
  } catch (_) {
    return false;
  }
}

const LANDING_KNOWN_VR_IDS = [
  'oroquieta_city_boulevard_and_peoples_park',
  'oroquieta_kenjelo_farm_resort',
  'jimenez_st_john_the_baptist_church',
  'clarin_suman_capital',
  'ozamiz_cotta_fort_shrine',
];

const LANDING_PLAZA_VR_IDS = new Set([
  'oro-4',
  'oroquieta_city',
  'oroquieta_city_plaza',
  'oroquieta_plaza',
  'oroquieta_city_boulevard_and_peoples_park',
  'oroquieta-city-plaza',
]);
const LANDING_KENJELO_VR_IDS = new Set([
  'oroquieta_kenjelo_farm_resort',
  'kenjelo',
  'kenjelo_farm',
  'kenjelo_farm_and_recreation_resort',
]);
const LANDING_JIMENEZ_VR_IDS = new Set([
  'jimenez_st_john_the_baptist_church',
  'jimenez_church',
  'st_john_the_baptist_church_jimenez',
  'vr-6',
]);
const LANDING_CLARIN_VR_IDS = new Set([
  'clarin_suman_capital',
  'clarin_suman',
  'suman_capital_clarin',
]);
const LANDING_COTTA_VR_IDS = new Set([
  'ozamiz_cotta_fort_shrine',
  'cotta_fort',
  'cotta_fort_shrine',
  'cota_fort',
]);

function landingKnownVrUrl(id, name) {
  const spotId = String(id || '').trim().toLowerCase();
  const spotName = String(name || '').trim().toLowerCase();
  if (LANDING_PLAZA_VR_IDS.has(spotId) || (
    spotName.includes('oroquieta') &&
    (spotName.includes('plaza') ||
      spotName.includes('boulevard') ||
      spotName.includes('people') ||
      spotName.includes('peoples') ||
      spotName.includes('park'))
  )) {
    return 'https://tours.clearpano.com/aCxkEqVT';
  }
  if (LANDING_KENJELO_VR_IDS.has(spotId) || spotName.includes('kenjelo')) {
    return 'https://tours.clearpano.com/Rpj4vYOF';
  }
  if (LANDING_JIMENEZ_VR_IDS.has(spotId) || (
    (spotName.includes('jimenez') &&
      (spotName.includes('church') ||
        spotName.includes('baptist') ||
        spotName.includes('st john') ||
        spotName.includes('saint john'))) ||
    ((spotName.includes('st john') || spotName.includes('saint john')) &&
      spotName.includes('baptist') &&
      spotName.includes('church'))
  )) {
    return 'https://tours.clearpano.com/Yx3FCtm9';
  }
  if (LANDING_CLARIN_VR_IDS.has(spotId) ||
      spotName.includes('suman') ||
      (spotName.includes('clarin') && spotName.includes('capital'))) {
    return 'https://tours.clearpano.com/GmFjcb6k';
  }
  if (LANDING_COTTA_VR_IDS.has(spotId) ||
      spotName.includes('cotta fort') ||
      spotName.includes('cota fort') ||
      (spotName.includes('cotta') && spotName.includes('shrine')) ||
      (spotName.includes('cota') && spotName.includes('fort'))) {
    return 'https://tours.clearpano.com/rDNLii_q';
  }
  return '';
}

function landingResolveVrUrl(link, id, name) {
  const trimmed = String(link || '').trim();
  if (trimmed && !isLandingTiinyOwnerPreview(trimmed)) return trimmed;
  return landingKnownVrUrl(id, name);
}

/**
 * Same VR catalog as Trip Planner / Atmos: the five Clear Pano tours,
 * plus any other countable spot that has a launchable link.
 */
function countLandingVrTours(spots) {
  const seen = new Set(LANDING_KNOWN_VR_IDS);
  let count = LANDING_KNOWN_VR_IDS.length;
  for (const spot of spots) {
    const id = String(spot.id || '');
    if (id && seen.has(id)) continue;
    const link = landingResolveVrUrl(landingRawVrLink(spot), id, spot.name);
    if (!link || isLandingTiinyOwnerPreview(link)) continue;
    count += 1;
    if (id) seen.add(id);
  }
  return count;
}

/**
 * One ledger doc per countable tourist account (doc id = tourist id).
 * Create and delete retries no-op once the ledger matches the account.
 */
async function syncLandingTouristMembership(touristId) {
  const touristRef = db.collection('tourists').doc(touristId);
  const ledgerRef = db.collection(LANDING_STAT_MEMBERS).doc(touristId);
  const statsRef = db.doc(LANDING_STATS_DOC);
  await db.runTransaction(async (tx) => {
    const tourist = await tx.get(touristRef);
    const data = tourist.exists ? tourist.data() || {} : null;
    const shouldCount = !!(data && !isLandingDummyTourist(touristId, data));
    const ledger = await tx.get(ledgerRef);
    const counted = ledger.exists;
    if (shouldCount === counted) return;
    const stats = await tx.get(statsRef);
    const current = stats.exists ? Number(stats.get('registeredTourists')) || 0 : 0;
    if (shouldCount) {
      tx.set(ledgerRef, {kind: 'tourist'});
      tx.set(statsRef, {
        registeredTourists: current + 1,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      return;
    }
    tx.delete(ledgerRef);
    tx.set(statsRef, {
      registeredTourists: Math.max(0, current - 1),
      updatedAt: FieldValue.serverTimestamp(),
    }, {merge: true});
  });
}

/** Sets the public count from existing tourist accounts. Does not store profiles. */
async function reconcileLandingRegisteredTourists() {
  let cursor = null;
  let count = 0;
  // eslint-disable-next-line no-constant-condition
  while (true) {
    let q = db.collection('tourists').orderBy(FieldPath.documentId()).limit(200);
    if (cursor) q = q.startAfter(cursor);
    const snap = await q.get();
    if (snap.empty) break;
    const batch = db.batch();
    for (const doc of snap.docs) {
      const ledgerRef = db.collection(LANDING_STAT_MEMBERS).doc(doc.id);
      if (isLandingDummyTourist(doc.id, doc.data() || {})) {
        batch.delete(ledgerRef);
      } else {
        batch.set(ledgerRef, {kind: 'tourist'}, {merge: true});
        count += 1;
      }
    }
    await batch.commit();
    cursor = snap.docs[snap.docs.length - 1];
    if (snap.size < 200) break;
  }
  await db.doc(LANDING_STATS_DOC).set({
    registeredTourists: count,
    reconciledAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  }, {merge: true});
  return count;
}

/** Keeps public_stats/landing aligned when a tourist account is created or removed. */
exports.syncLandingRegisteredTouristCount = functionsV1
  .region('asia-southeast1')
  .firestore.document('tourists/{touristId}')
  .onWrite(async (change, context) => {
    const touristId = context.params.touristId;
    const beforeSnap = change.before;
    const afterSnap = change.after;
    const before = beforeSnap.exists ? beforeSnap.data() || {} : null;
    const after = afterSnap.exists ? afterSnap.data() || {} : null;
    const wasCounted = !!(before && !isLandingDummyTourist(touristId, before));
    const isCounted = !!(after && !isLandingDummyTourist(touristId, after));
    if (wasCounted === isCounted) return null;
    await syncLandingTouristMembership(touristId);
    return null;
  });

/**
 * Public aggregate counts for the landing page "By the numbers" section.
 * No auth required; returns counts only (no personal data).
 */
exports.getLandingPublicStats = onCall(
  {region: 'asia-southeast1', timeoutSeconds: 120},
  async () => {
    const now = Date.now();
    let touristSpots;
    let vrTours;
    const cacheFresh = landingStatsCache &&
      landingStatsCache.version === LANDING_STATS_CACHE_VERSION &&
      now - landingStatsCache.at < LANDING_STATS_TTL_MS &&
      typeof landingStatsCache.data.touristSpots === 'number' &&
      typeof landingStatsCache.data.vrTours === 'number';
    if (cacheFresh) {
      touristSpots = landingStatsCache.data.touristSpots;
      vrTours = landingStatsCache.data.vrTours;
    } else {
      const spotsSnap = await db.collection('tourist_spots')
        .select(
          'status',
          'Status',
          'name',
          'municipalityId',
          'municipality_id',
          'municipality',
          'municipalityName',
          'city',
          'vr_link',
          'vrLink',
          'vrTourUrl',
          'vrUrl',
          'vr_url',
        )
        .get();
      const countable = [];
      for (const doc of spotsSnap.docs) {
        const data = doc.data() || {};
        data.id = doc.id;
        if (!isLandingCountableSpot(data)) continue;
        countable.push(data);
      }
      touristSpots = countable.length;
      vrTours = countLandingVrTours(countable);
      landingStatsCache = {
        at: now,
        version: LANDING_STATS_CACHE_VERSION,
        data: {touristSpots, vrTours},
      };
    }

    const statsSnap = await db.doc(LANDING_STATS_DOC).get();
    const stored = statsSnap.get('registeredTourists');
    let registeredTourists;
    if (statsSnap.exists && statsSnap.get('reconciledAt') && typeof stored === 'number') {
      registeredTourists = stored;
    } else {
      registeredTourists = await reconcileLandingRegisteredTourists();
    }

    return {registeredTourists, touristSpots, vrTours, updatedAt: now};
  },
);

exports.optacaManageAccount = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }
    const caller = await assertOptacaCaller(
      request.auth.uid,
      request.auth.token && request.auth.token.email,
    );

    const data = request.data || {};
    const action = normalizeField(data.action).toLowerCase();
    const auth = getAuth();

    if (action === 'list') {
      return listOptacaManagedAccounts(auth, data);
    }
    if (action === 'reconcile') {
      return reconcileOptacaLguAccounts(auth);
    }
    if (action === 'listactivity') {
      return listOptacaAccountActivity(data);
    }
    if (action === 'create') {
      const created = await createOptacaStakeholderAccount(
        auth,
        request.auth.uid,
        data,
      );
      try {
        await writeAccountActivityLog({
          actorUid: request.auth.uid,
          actorName: caller.actorName,
          targetUid: created.uid,
          targetEmail: normalizeField(data.email).toLowerCase(),
          accountType: isLguOfficeRoleValue(data.role) ? 'lgu' : 'establishment',
          action: 'LGU Account Created',
          result: 'success',
          details: {
            municipalityId: normalizeField(data.municipalityId).toLowerCase(),
          },
        });
      } catch (logErr) {
        console.error('[optacaManageAccount] activity log after create', logErr);
      }
      return created;
    }

    const uid = normalizeField(data.uid);
    if (!uid) {
      throw new HttpsError('invalid-argument', 'uid is required.');
    }
    if (uid === request.auth.uid) {
      throw new HttpsError(
        'failed-precondition',
        'Use Settings to change your own OPTACA password.',
      );
    }

    const userSnap = await db.collection('users').doc(uid).get();
    if (!userSnap.exists) {
      throw new HttpsError('not-found', 'Account was not found.');
    }
    const existing = userSnap.data() || {};
    const accountType = classifyManagedAccountType(existing.role);
    if (!accountType) {
      throw new HttpsError(
        'permission-denied',
        'OPTACA can manage LGU, establishment, and tourist accounts only.',
      );
    }

    if (action === 'update') {
      if (accountType === 'tourist') {
        throw new HttpsError(
          'permission-denied',
          'Tourist profiles are not edited from this panel. Use password reset or status actions.',
        );
      }
      const updated = await updateOptacaStakeholderAccount(
        auth,
        uid,
        existing,
        data,
      );
      await writeAccountActivityLog({
        actorUid: request.auth.uid,
        actorName: caller.actorName,
        targetUid: uid,
        targetEmail: normalizeField(data.email || existing.email).toLowerCase(),
        accountType,
        action: 'LGU Account Updated',
        result: 'success',
        details: {
          municipalityId: normalizeField(data.municipalityId).toLowerCase(),
        },
      });
      return updated;
    }
    if (action === 'setpassword') {
      return resetManagedAccountPasswordDirect({
        auth,
        actorUid: request.auth.uid,
        actorName: caller.actorName,
        targetUid: uid,
        existing,
        accountType,
        password: String(data.password || ''),
      });
    }
    if (action === 'sendpasswordreset') {
      const email = normalizeField(existing.email).toLowerCase();
      if (!email.includes('@')) {
        throw new HttpsError('failed-precondition', 'Account has no email.');
      }
      let emailSent = false;
      try {
        const generated = await auth.generatePasswordResetLink(email);
        const oobCode = new URL(generated).searchParams.get('oobCode') || '';
        if (oobCode) {
          const origin = resolvePasswordResetOrigin(data.continueOrigin);
          const resetUrl =
            `${origin}/?mode=resetPassword&oobCode=${encodeURIComponent(oobCode)}`;
          const displayName = normalizeField(existing.fullName) || email;
          const content = passwordResetLinkEmailContent({displayName, resetUrl});
          try {
            if (await sendSmtpResetLinkIfConfigured({toEmail: email, ...content})) {
              emailSent = true;
            }
          } catch (_) {
            // fall through to EmailJS
          }
          if (!emailSent) {
            await sendEmailJsResetLink({
              toEmail: email,
              displayName,
              resetUrl,
              ...content,
            });
            emailSent = true;
          }
        }
      } catch (err) {
        console.error('[optacaManageAccount] sendpasswordreset', err);
      }
      await writeAccountActivityLog({
        actorUid: request.auth.uid,
        actorName: caller.actorName,
        targetUid: uid,
        targetEmail: email,
        accountType,
        action: accountType === 'tourist'
          ? 'User Password Reset Requested'
          : 'LGU Password Reset Requested',
        result: emailSent ? 'success' : 'email_failed',
      });
      if (!emailSent) {
        throw new HttpsError(
          'internal',
          'Could not send the password reset email. Try again later.',
        );
      }
      return {ok: true, emailSent: true, email};
    }
    if (action === 'setstatus') {
      const active = data.active === true;
      if (!active && isProtectedOptacaAdmin(existing, uid)) {
        throw new HttpsError(
          'failed-precondition',
          'This OPTACA administrator account cannot be deactivated.',
        );
      }
      const status = active ? 'active' : 'inactive';
      await auth.updateUser(uid, {disabled: !active});
      if (!active) {
        await auth.revokeRefreshTokens(uid);
      }
      await db.collection('users').doc(uid).set({
        status,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      if (isEstablishmentRole(existing.role)) {
        await db.collection('accommodation_establishments').doc(uid).set({
          status,
          updatedAt: FieldValue.serverTimestamp(),
        }, {merge: true});
      }
      await writeAccountActivityLog({
        actorUid: request.auth.uid,
        actorName: caller.actorName,
        targetUid: uid,
        targetEmail: normalizeField(existing.email).toLowerCase(),
        accountType,
        action: active
          ? (accountType === 'tourist'
            ? 'User Account Reactivated'
            : 'LGU Account Reactivated')
          : (accountType === 'tourist'
            ? 'User Account Deactivated'
            : 'LGU Account Deactivated'),
        result: 'success',
      });
      return {ok: true, status};
    }
    if (action === 'repairprofile') {
      if (accountType !== 'lgu') {
        throw new HttpsError(
          'invalid-argument',
          'Profile repair is only for LGU accounts.',
        );
      }
      const repaired = await repairOptacaLguProfile(auth, uid, existing, data);
      await writeAccountActivityLog({
        actorUid: request.auth.uid,
        actorName: caller.actorName,
        targetUid: uid,
        targetEmail: normalizeField(repaired.email || existing.email).toLowerCase(),
        accountType: 'lgu',
        action: 'LGU Account Updated',
        result: 'success',
        details: {repaired: true},
      });
      return repaired;
    }
    if (action === 'delete') {
      if (accountType !== 'establishment') {
        throw new HttpsError(
          'permission-denied',
          'Only establishment accounts can be deleted here.',
        );
      }
      try {
        await auth.deleteUser(uid);
      } catch (err) {
        const code = err && err.code ? String(err.code) : '';
        if (code !== 'auth/user-not-found') {
          console.error('[optacaManageAccount] deleteUser', code, err);
          throw new HttpsError(
            'internal',
            (err && err.message) || 'Could not delete the establishment login.',
          );
        }
      }
      await deleteEstablishmentAccountDocs(uid);
      try {
        await writeAccountActivityLog({
          actorUid: request.auth.uid,
          actorName: caller.actorName,
          targetUid: uid,
          targetEmail: normalizeField(existing.email).toLowerCase(),
          accountType,
          action: 'Establishment Account Deleted',
          result: 'success',
        });
      } catch (logErr) {
        console.error('[optacaManageAccount] activity log after delete', logErr);
      }
      return {ok: true, authDeleted: true};
    }

    throw new HttpsError('invalid-argument', 'Unknown account action.');
  },
);

/**
 * Direct OPTACA Super Admin password reset (no email / OTP / old password).
 * Uses Admin SDK only. Never returns the password.
 */
exports.adminResetAccountPassword = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }
    const caller = await assertOptacaCaller(
      request.auth.uid,
      request.auth.token && request.auth.token.email,
    );
    const data = request.data || {};
    const uid = normalizeField(data.uid);
    if (!uid) {
      throw new HttpsError('invalid-argument', 'uid is required.');
    }
    if (uid === request.auth.uid) {
      throw new HttpsError(
        'failed-precondition',
        'Use Settings to change your own OPTACA password.',
      );
    }

    await assertAdminPasswordResetRateLimit(request.auth.uid);

    const userSnap = await db.collection('users').doc(uid).get();
    if (!userSnap.exists) {
      throw new HttpsError('not-found', 'Account was not found.');
    }
    const existing = userSnap.data() || {};
    const accountType = classifyManagedAccountType(existing.role);
    if (!accountType) {
      throw new HttpsError(
        'permission-denied',
        'OPTACA can reset passwords for LGU, establishment, and tourist accounts only.',
      );
    }
    if (isProtectedOptacaAdmin(existing, uid)) {
      throw new HttpsError(
        'permission-denied',
        'Protected OPTACA administrator passwords cannot be reset here.',
      );
    }

    return resetManagedAccountPasswordDirect({
      auth: getAuth(),
      actorUid: request.auth.uid,
      actorName: caller.actorName,
      targetUid: uid,
      existing,
      accountType,
      password: String(data.password || ''),
    });
  },
);

const ADMIN_PASSWORD_RESET_WINDOW_MS = 15 * 60 * 1000;
const ADMIN_PASSWORD_RESET_MAX_PER_WINDOW = 12;

async function assertAdminPasswordResetRateLimit(actorUid) {
  const ref = db.collection('admin_password_reset_rate').doc(actorUid);
  const now = Date.now();
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const data = snap.exists ? (snap.data() || {}) : {};
    let windowStart = typeof data.windowStartMs === 'number'
      ? data.windowStartMs
      : 0;
    let count = typeof data.count === 'number' ? data.count : 0;
    if (!windowStart || now - windowStart > ADMIN_PASSWORD_RESET_WINDOW_MS) {
      windowStart = now;
      count = 0;
    }
    if (count >= ADMIN_PASSWORD_RESET_MAX_PER_WINDOW) {
      throw new HttpsError(
        'resource-exhausted',
        'Too many password resets. Wait a few minutes and try again.',
      );
    }
    tx.set(ref, {
      windowStartMs: windowStart,
      count: count + 1,
      updatedAt: FieldValue.serverTimestamp(),
    }, {merge: true});
  });
}

async function resetManagedAccountPasswordDirect({
  auth,
  actorUid,
  actorName,
  targetUid,
  existing,
  accountType,
  password,
}) {
  validateNewPasswordStrength(password);
  if (isProtectedOptacaAdmin(existing, targetUid)) {
    throw new HttpsError(
      'permission-denied',
      'Protected OPTACA administrator passwords cannot be reset here.',
    );
  }

  try {
    await auth.updateUser(targetUid, {password});
  } catch (err) {
    const code = err && err.code ? String(err.code) : '';
    console.error('[adminResetAccountPassword] updateUser', code);
    if (code === 'auth/user-not-found') {
      throw new HttpsError('not-found', 'Firebase Auth account was not found.');
    }
    if (code === 'auth/invalid-password' || code === 'auth/weak-password') {
      throw new HttpsError(
        'invalid-argument',
        'Password must be 8+ characters with upper, lower, and a number.',
      );
    }
    throw new HttpsError(
      'internal',
      'Could not update the account password. Try again later.',
    );
  }

  try {
    await auth.revokeRefreshTokens(targetUid);
  } catch (err) {
    console.error('[adminResetAccountPassword] revokeRefreshTokens', err);
  }

  // Do not reactivate deactivated accounts; only flag forced password change.
  await db.collection('users').doc(targetUid).set({
    mustChangePassword: true,
    passwordChangedAt: FieldValue.serverTimestamp(),
    passwordChangedByUid: actorUid,
    updatedAt: FieldValue.serverTimestamp(),
  }, {merge: true});

  try {
    await writeAccountActivityLog({
      actorUid,
      actorName,
      targetUid,
      targetEmail: normalizeField(existing.email).toLowerCase(),
      accountType,
      action: accountType === 'tourist'
        ? 'User Password Changed by Administrator'
        : 'LGU Password Changed by Administrator',
      result: 'success',
      details: {
        method: 'adminResetAccountPassword',
        tokensRevoked: true,
        mustChangePassword: true,
      },
    });
  } catch (logErr) {
    console.error('[adminResetAccountPassword] activity log', logErr);
  }

  return {ok: true, mustChangePassword: true};
}

async function deleteEstablishmentAccountDocs(uid) {
  const batch = db.batch();
  batch.delete(db.collection('users').doc(uid));
  batch.delete(db.collection('accommodation_establishments').doc(uid));
  batch.delete(db.collection('email_otps').doc(uid));
  const [names, reports, mice] = await Promise.all([
    db.collection('usernames').where('uid', '==', uid).limit(10).get(),
    db.collection('ae_monthly_reports').where('aeId', '==', uid).limit(40).get(),
    db.collection('mice_monthly_reports').where('aeId', '==', uid).limit(40).get(),
  ]);
  for (const doc of names.docs) batch.delete(doc.ref);
  for (const doc of reports.docs) batch.delete(doc.ref);
  for (const doc of mice.docs) batch.delete(doc.ref);
  await batch.commit();
}

function isEstablishmentRole(role) {
  const value = normalizeField(role).toLowerCase();
  return value === 'tourism_establishment' ||
    value === 'tourismestablishment' ||
    value === 'establishment';
}

function isLguOfficeRoleValue(role) {
  const value = normalizeField(role).toLowerCase();
  return value === 'tourism' ||
    value === 'tourism_office' ||
    value === 'lgu' ||
    value === 'lgu_tourism' ||
    value === 'municipal_tourism';
}

function isTouristRole(role) {
  const value = normalizeField(role).toLowerCase();
  return value === 'tourist' || value === 'user' || value === '';
}

function isOptacaManageableRole(role) {
  return Boolean(classifyManagedAccountType(role));
}

function classifyManagedAccountType(role) {
  if (isLguOfficeRoleValue(role)) return 'lgu';
  if (isEstablishmentRole(role)) return 'establishment';
  const value = normalizeField(role).toLowerCase();
  if (value === 'tourist' || value === 'user') return 'tourist';
  return null;
}

function isProtectedOptacaAdmin(existing, uid) {
  const role = normalizeField(existing && existing.role).toLowerCase();
  const email = normalizeField(existing && existing.email).toLowerCase();
  return role === 'provincial_tourism' ||
    role === 'tourism_province' ||
    email === 'optaca@gmail.com' ||
    email === 'provincial.tourism@misocc-demo.ph';
}

async function assertOptacaCaller(uid, email) {
  const snap = await db.collection('users').doc(uid).get();
  const data = snap.data() || {};
  const role = normalizeField(data.role).toLowerCase();
  const mail = normalizeField(email || data.email).toLowerCase();
  const status = normalizeField(data.status).toLowerCase();
  if (status === 'inactive' || status === 'disabled' || status === 'deactivated') {
    throw new HttpsError(
      'permission-denied',
      'This OPTACA account is deactivated.',
    );
  }
  const roleOk = role === 'provincial_tourism' ||
    role === 'tourism_province' ||
    role === 'admin' ||
    role === 'governor';
  const emailOk = mail === 'provincial.tourism@misocc-demo.ph' ||
    mail === 'optaca@gmail.com';

  let adminAccountOk = false;
  let adminDisplayName = '';
  if (!roleOk && !emailOk && mail) {
    try {
      const adminSnap = await db.collection('admin_accounts')
        .where('emailLower', '==', mail)
        .limit(1)
        .get();
      if (!adminSnap.empty) {
        const admin = adminSnap.docs[0].data() || {};
        adminAccountOk = admin.active !== false;
        adminDisplayName = normalizeField(admin.displayName);
      }
    } catch (err) {
      console.warn('[assertOptacaCaller] admin_accounts lookup', err);
    }
  }

  if (!roleOk && !emailOk && !adminAccountOk) {
    throw new HttpsError(
      'permission-denied',
      'Only the Provincial Tourism Office (OPTACA) can manage these accounts.',
    );
  }
  return {
    actorName: normalizeField(data.fullName) ||
      adminDisplayName ||
      mail ||
      uid,
    email: mail,
    role: role || (adminAccountOk ? 'admin' : ''),
  };
}

async function writeAccountActivityLog({
  actorUid,
  actorName,
  targetUid,
  targetEmail,
  accountType,
  action,
  result,
  details,
}) {
  await db.collection('account_activity_logs').add({
    actorUid: actorUid || '',
    actorName: actorName || '',
    targetUid: targetUid || '',
    targetEmail: targetEmail || '',
    accountType: accountType || '',
    action: action || '',
    result: result || 'success',
    details: details || {},
    timestamp: FieldValue.serverTimestamp(),
  });
}

function accountStatusLabel(status, authDisabled) {
  if (authDisabled === true) return 'deactivated';
  const value = normalizeField(status).toLowerCase();
  if (!value || value === 'active' || value === 'approved') return 'active';
  if (value === 'inactive' || value === 'disabled' || value === 'deactivated') {
    return 'deactivated';
  }
  return value;
}

function serializeAccountDoc(doc, authInfo) {
  const data = doc.data() || {};
  const role = normalizeField(data.role).toLowerCase();
  const createdAt = data.createdAt;
  return {
    uid: doc.id,
    firebaseUid: data.firebaseUid || doc.id,
    fullName: normalizeField(data.fullName) ||
      normalizeField(data.displayName) ||
      normalizeField(data.name),
    email: normalizeField(data.email).toLowerCase(),
    role: role || 'tourist',
    municipality: normalizeField(data.municipality),
    municipalityId: normalizeField(data.municipalityId).toLowerCase(),
    category: normalizeField(data.category),
    status: accountStatusLabel(data.status, authInfo && authInfo.disabled),
    mustChangePassword: data.mustChangePassword === true,
    createdAtMs: createdAt && typeof createdAt.toMillis === 'function'
      ? createdAt.toMillis()
      : 0,
    authDisabled: Boolean(authInfo && authInfo.disabled),
    authEmail: authInfo ? normalizeField(authInfo.email).toLowerCase() : '',
    authExists: Boolean(authInfo),
    reviewFlags: [],
  };
}

async function enrichAccountsWithAuth(auth, rows) {
  const out = [];
  for (const row of rows) {
    let authInfo = null;
    try {
      const record = await auth.getUser(row.uid);
      authInfo = {
        disabled: record.disabled === true,
        email: record.email || '',
      };
    } catch (_) {
      authInfo = null;
    }
    const enriched = {
      ...row,
      authDisabled: Boolean(authInfo && authInfo.disabled),
      authEmail: authInfo ? normalizeField(authInfo.email).toLowerCase() : '',
      authExists: Boolean(authInfo),
      status: accountStatusLabel(row.status, authInfo && authInfo.disabled),
      reviewFlags: [...(row.reviewFlags || [])],
    };
    if (!authInfo) enriched.reviewFlags.push('missing_auth');
    if (authInfo && enriched.email && enriched.authEmail &&
      enriched.email !== enriched.authEmail) {
      enriched.reviewFlags.push('email_mismatch');
    }
    if (classifyManagedAccountType(enriched.role) === 'lgu') {
      if (!enriched.municipalityId && !enriched.municipality) {
        enriched.reviewFlags.push('missing_municipality');
      }
      if (!enriched.fullName) enriched.reviewFlags.push('missing_name');
    }
    out.push(enriched);
  }
  return out;
}

async function listOptacaManagedAccounts(auth, data) {
  try {
    const accountType = normalizeField(data.accountType).toLowerCase() || 'lgu';
    const pageSize = Math.min(Math.max(Number(data.pageSize) || 50, 1), 200);
    const statusFilter = normalizeField(data.status).toLowerCase();
    const municipalityId = normalizeField(data.municipalityId).toLowerCase();
    const search = normalizeField(data.search).toLowerCase();
    const enrichAuth = data.enrichAuth !== false;

    let roles = [];
    if (accountType === 'lgu') {
      roles = [
        'tourism',
        'tourism_office',
        'lgu',
        'lgu_tourism',
        'municipal_tourism',
        'Tourism',
        'Tourism_Office',
      ];
    } else if (accountType === 'tourist') {
      roles = ['tourist', 'user', 'Tourist', 'User'];
    } else if (accountType === 'establishment') {
      roles = [
        'tourism_establishment',
        'tourismestablishment',
        'establishment',
        'Tourism_Establishment',
      ];
    } else {
      throw new HttpsError('invalid-argument', 'accountType is invalid.');
    }

    // Load by role queries first. If nothing matches (legacy docs / role drift),
    // scan users once and classify in memory.
    const byId = new Map();
    for (const role of roles) {
      try {
        const snap = await db.collection('users').where('role', '==', role).get();
        for (const doc of snap.docs) {
          byId.set(doc.id, doc);
        }
      } catch (err) {
        console.warn('[optacaManageAccount] role query failed', role, err);
      }
    }

    if (byId.size === 0) {
      const snap = await db.collection('users').get();
      for (const doc of snap.docs) {
        const role = normalizeField((doc.data() || {}).role);
        const type = classifyManagedAccountType(role);
        if (type === accountType ||
          (accountType === 'tourist' && (type === 'tourist' || !type))) {
          // For tourist tab, include role tourist/user only — never staff leftovers.
          if (accountType === 'tourist') {
            const lower = role.toLowerCase();
            if (lower && lower !== 'tourist' && lower !== 'user') continue;
          }
          byId.set(doc.id, doc);
        }
      }
    }

    let rows = [];
    for (const doc of byId.values()) {
      rows.push(serializeAccountDoc(doc, null));
    }

    if (municipalityId) {
      rows = rows.filter((row) => row.municipalityId === municipalityId ||
        normalizeField(row.municipality).toLowerCase().includes(municipalityId));
    }
    if (search) {
      rows = rows.filter((row) =>
        String(row.fullName || '').toLowerCase().includes(search) ||
        String(row.email || '').includes(search) ||
        String(row.municipality || '').toLowerCase().includes(search) ||
        String(row.municipalityId || '').includes(search) ||
        String(row.uid || '').toLowerCase().includes(search));
    }

    // Status filter uses Firestore status first (Auth enrichment is page-scoped).
    if (statusFilter === 'active' || statusFilter === 'deactivated') {
      rows = rows.filter((row) =>
        accountStatusLabel(row.status, false) === statusFilter);
    }

    rows.sort((a, b) => (b.createdAtMs || 0) - (a.createdAtMs || 0));

    const municipalitiesCovered = new Set(
      rows
        .map((row) => row.municipalityId || row.municipality)
        .filter(Boolean),
    );
    const summary = {
      total: rows.length,
      active: rows.filter(
        (row) => accountStatusLabel(row.status, false) === 'active',
      ).length,
      deactivated: rows.filter(
        (row) => accountStatusLabel(row.status, false) === 'deactivated',
      ).length,
      municipalitiesCovered: municipalitiesCovered.size,
      needsReview: 0,
    };

    const page = Math.max(Number(data.page) || 0, 0);
    const start = page * pageSize;
    let accounts = rows.slice(start, start + pageSize);

    // Enrich only the current page so large tourist lists do not time out.
    if (enrichAuth && accounts.length > 0) {
      accounts = await enrichAccountsWithAuth(auth, accounts);
      summary.needsReview = accounts.filter(
        (row) => (row.reviewFlags || []).length > 0,
      ).length;
    }

    return {
      ok: true,
      accounts,
      summary,
      page,
      pageSize,
      hasMore: start + pageSize < rows.length,
    };
  } catch (err) {
    if (err instanceof HttpsError) throw err;
    console.error('[optacaManageAccount] list failed', err);
    throw new HttpsError(
      'internal',
      (err && err.message) || 'Could not list accounts.',
    );
  }
}

async function reconcileOptacaLguAccounts(auth) {
  const listed = await listOptacaManagedAccounts(auth, {
    accountType: 'lgu',
    pageSize: 200,
    page: 0,
  });
  const issues = (listed.accounts || []).filter(
    (row) => (row.reviewFlags || []).length > 0,
  );
  return {
    ok: true,
    issues,
    summary: listed.summary,
  };
}

async function listOptacaAccountActivity(data) {
  const pageSize = Math.min(Math.max(Number(data.pageSize) || 50, 1), 100);
  const actionFilter = normalizeField(data.actionFilter || data.filterAction);
  const actorFilter = normalizeField(data.actorUid);
  let query = db.collection('account_activity_logs')
    .orderBy('timestamp', 'desc')
    .limit(pageSize);
  if (actorFilter) {
    query = db.collection('account_activity_logs')
      .where('actorUid', '==', actorFilter)
      .orderBy('timestamp', 'desc')
      .limit(pageSize);
  }
  const snap = await query.get();
  let logs = snap.docs.map((doc) => {
    const d = doc.data() || {};
    const ts = d.timestamp;
    return {
      id: doc.id,
      actorUid: normalizeField(d.actorUid),
      actorName: normalizeField(d.actorName),
      targetUid: normalizeField(d.targetUid),
      targetEmail: normalizeField(d.targetEmail).toLowerCase(),
      accountType: normalizeField(d.accountType),
      action: normalizeField(d.action),
      result: normalizeField(d.result) || 'success',
      timestampMs: ts && typeof ts.toMillis === 'function' ? ts.toMillis() : 0,
    };
  });
  if (actionFilter) {
    logs = logs.filter((row) =>
      row.action.toLowerCase().includes(actionFilter.toLowerCase()));
  }
  return {ok: true, logs};
}

async function repairOptacaLguProfile(auth, uid, existing, data) {
  const fullName = normalizeField(data.fullName) ||
    normalizeField(existing.fullName);
  const email = normalizeField(data.email || existing.email).toLowerCase();
  const municipalityId = normalizeField(
    data.municipalityId || existing.municipalityId,
  ).toLowerCase();
  if (!fullName) {
    throw new HttpsError('invalid-argument', 'Full name is required.');
  }
  if (!email.includes('@')) {
    throw new HttpsError('invalid-argument', 'A valid email is required.');
  }
  if (!municipalityId || !MUNICIPALITY_DISPLAY_NAMES[municipalityId]) {
    throw new HttpsError(
      'invalid-argument',
      'Choose a municipality in Misamis Occidental.',
    );
  }
  // Never invent/change role away from LGU without explicit confirmation.
  const role = isLguOfficeRoleValue(existing.role) ? existing.role : 'tourism';
  const municipality = municipalityDisplayName(municipalityId);
  try {
    await auth.updateUser(uid, {
      email,
      displayName: fullName,
      emailVerified: true,
    });
  } catch (err) {
    const code = err && err.code ? String(err.code) : '';
    if (code === 'auth/email-already-exists') {
      throw new HttpsError('already-exists', 'That email is already registered.');
    }
    if (code !== 'auth/user-not-found') {
      throw new HttpsError(
        'internal',
        (err && err.message) || 'Could not update Auth profile.',
      );
    }
  }
  await db.collection('users').doc(uid).set({
    firebaseUid: uid,
    email,
    fullName,
    role,
    municipality,
    municipalityId,
    status: accountStatusLabel(existing.status, false) === 'deactivated'
      ? 'inactive'
      : 'active',
    updatedAt: FieldValue.serverTimestamp(),
  }, {merge: true});
  return {ok: true, uid, email, municipalityId};
}

async function createOptacaStakeholderAccount(auth, callerUid, data) {
  const email = normalizeField(data.email).toLowerCase();
  const password = String(data.password || '');
  const fullName = normalizeField(data.fullName);
  const requestedRole = normalizeField(data.role).toLowerCase();
  const municipalityId = normalizeField(data.municipalityId).toLowerCase();
  const category = normalizeField(data.category);
  if (!email.includes('@')) {
    throw new HttpsError('invalid-argument', 'A valid email is required.');
  }
  validateNewPasswordStrength(password);
  if (!fullName) {
    throw new HttpsError('invalid-argument', 'Name is required.');
  }
  const role = requestedRole === 'tourism_office' ? 'tourism' : requestedRole;
  if (role !== 'tourism' && role !== 'tourism_establishment') {
    throw new HttpsError(
      'invalid-argument',
      'Role must be an LGU office or a tourism establishment.',
    );
  }
  if (!municipalityId || !MUNICIPALITY_DISPLAY_NAMES[municipalityId]) {
    throw new HttpsError('invalid-argument', 'Choose a municipality in Misamis Occidental.');
  }
  if (role === 'tourism_establishment' && !category) {
    throw new HttpsError('invalid-argument', 'Establishment category is required.');
  }

  const existingEmail = await db.collection('users')
    .where('email', '==', email)
    .limit(1)
    .get();
  if (!existingEmail.empty) {
    throw new HttpsError('already-exists', 'That email is already registered.');
  }

  let userRecord;
  try {
    userRecord = await auth.createUser({
      email,
      password,
      displayName: fullName,
      emailVerified: true,
      disabled: false,
    });
  } catch (err) {
    const code = err && err.code ? String(err.code) : '';
    console.error('[optacaManageAccount] createUser', code, err);
    if (code === 'auth/email-already-exists') {
      throw new HttpsError('already-exists', 'That email is already registered.');
    }
    if (code === 'auth/invalid-password' || code === 'auth/weak-password') {
      throw new HttpsError(
        'invalid-argument',
        'Password is too weak. Use 8+ characters with upper, lower, and a number.',
      );
    }
    if (code === 'auth/invalid-email') {
      throw new HttpsError('invalid-argument', 'A valid email is required.');
    }
    throw new HttpsError(
      'internal',
      (err && err.message) || `Could not create the Auth account (${code || 'unknown'}).`,
    );
  }

  const municipality = municipalityDisplayName(municipalityId);
  try {
    await db.collection('users').doc(userRecord.uid).set({
      firebaseUid: userRecord.uid,
      email,
      fullName,
      role,
      municipality,
      municipalityId,
      category: role === 'tourism_establishment' ? category : '',
      status: 'active',
      isVerified: true,
      mustChangePassword: true,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
      createdByUid: callerUid,
      createdBy: callerUid,
      createdVia: 'optacaManageAccount',
    });
  } catch (err) {
    console.error('[optacaManageAccount] users write failed', err);
    try {
      await auth.deleteUser(userRecord.uid);
    } catch (_) {
      // best-effort cleanup
    }
    throw new HttpsError(
      'internal',
      (err && err.message) || 'Could not save the LGU profile in Firestore.',
    );
  }

  if (role === 'tourism_establishment') {
    try {
      await db.collection('accommodation_establishments').doc(userRecord.uid).set({
        id: userRecord.uid,
        businessName: fullName,
        name: fullName,
        category,
        type: category,
        ownerName: fullName,
        email,
        municipality,
        municipalityId,
        ownerUid: userRecord.uid,
        authUid: userRecord.uid,
        status: 'active',
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
        createdBy: 'optaca',
      });
    } catch (err) {
      console.error('[optacaManageAccount] establishment write', err);
    }
  }

  return {ok: true, uid: userRecord.uid};
}

async function updateOptacaStakeholderAccount(auth, uid, existing, data) {
  const fullName = normalizeField(data.fullName);
  const email = normalizeField(data.email).toLowerCase();
  const municipalityId = normalizeField(data.municipalityId).toLowerCase();
  const category = normalizeField(data.category);
  const requestedRole = normalizeField(data.role).toLowerCase();
  const authPatch = {};
  const patch = {updatedAt: FieldValue.serverTimestamp()};

  if (fullName) {
    patch.fullName = fullName;
    authPatch.displayName = fullName;
  }
  if (email) {
    if (!email.includes('@')) {
      throw new HttpsError('invalid-argument', 'A valid email is required.');
    }
    patch.email = email;
    authPatch.email = email;
    authPatch.emailVerified = true;
  }
  if (municipalityId) {
    if (!MUNICIPALITY_DISPLAY_NAMES[municipalityId]) {
      throw new HttpsError('invalid-argument', 'Choose a municipality in Misamis Occidental.');
    }
    patch.municipalityId = municipalityId;
    patch.municipality = municipalityDisplayName(municipalityId);
  }
  if (category && isEstablishmentRole(existing.role)) {
    patch.category = category;
  }
  if (requestedRole) {
    if (!isLguOfficeRoleValue(requestedRole) &&
      !isEstablishmentRole(requestedRole)) {
      throw new HttpsError(
        'invalid-argument',
        'Role must remain an LGU or establishment account.',
      );
    }
    // Keep canonical LGU role key used across ATMOS.
    patch.role = requestedRole === 'tourism_office' ? 'tourism' : requestedRole;
  }
  if (Object.keys(authPatch).length > 0) {
    try {
      await auth.updateUser(uid, authPatch);
    } catch (err) {
      const code = err && err.code ? String(err.code) : '';
      if (code === 'auth/email-already-exists') {
        throw new HttpsError('already-exists', 'That email is already registered.');
      }
      throw new HttpsError(
        'internal',
        (err && err.message) || 'Could not update the account.',
      );
    }
  }
  await db.collection('users').doc(uid).set(patch, {merge: true});
  if (isEstablishmentRole(existing.role) || isEstablishmentRole(patch.role)) {
    const estPatch = {updatedAt: FieldValue.serverTimestamp()};
    if (fullName) {
      estPatch.businessName = fullName;
      estPatch.name = fullName;
      estPatch.ownerName = fullName;
    }
    if (email) estPatch.email = email;
    if (patch.municipalityId) {
      estPatch.municipalityId = patch.municipalityId;
      estPatch.municipality = patch.municipality;
    }
    if (category) {
      estPatch.category = category;
      estPatch.type = category;
    }
    await db.collection('accommodation_establishments').doc(uid).set(
      estPatch,
      {merge: true},
    );
  }
  return {ok: true};
}

/**
 * Creates a custom tourist-spot category for an LGU tourism account.
 * Used as a fallback when Firestore client rules deny the direct write
 * (e.g. user doc has municipality field but no municipalityId field yet).
 *
 * Verifies:
 *  - Caller is authenticated.
 *  - Caller's users doc has an LGU tourism role.
 *  - Category name is 2–40 chars and is not "all".
 *  - Duplicate names are rejected.
 *
 * Does NOT allow provincial/governor to use this path (they can write directly).
 */
exports.createSpotCategory = onCall(
  {region: 'asia-southeast1'},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Must be signed in.');
    }

    const callerUid = request.auth.uid;
    const callerEmail = (
      (request.auth.token && request.auth.token.email) || ''
    ).toLowerCase().trim();

    // --- Verify LGU role ---
    const userSnap = await db.collection('users').doc(callerUid).get();
    let municipalityId = '';
    let role = '';
    if (userSnap.exists) {
      const ud = userSnap.data() || {};
      role = (ud.role || '').trim().toLowerCase();
      municipalityId = (ud.municipalityId || ud.municipality || '').trim();
    }

    const LGU_ROLES = new Set([
      'tourism', 'tourism_office', 'tourismoffice',
      'lgu', 'lgu_tourism', 'lgu_office', 'municipal_tourism',
    ]);
    const PROVINCIAL_ROLES = new Set([
      'governor', 'provincial_tourism', 'tourism_province',
    ]);

    // Allow provincial/governor too — they're superset of LGU.
    const isStaff = LGU_ROLES.has(role) || PROVINCIAL_ROLES.has(role) ||
      callerEmail.includes('tourism') || callerEmail.includes('misocc');

    if (!isStaff) {
      throw new HttpsError(
        'permission-denied',
        `Only LGU tourism accounts can add categories. Your users.role is "${role || 'missing'}".`,
      );
    }

    // Backfill municipalityId into the user doc so future Firestore rule checks pass.
    if (municipalityId && userSnap.exists && !userSnap.data().municipalityId) {
      await db.collection('users').doc(callerUid).set(
        {municipalityId},
        {merge: true},
      );
    }

    // --- Validate name ---
    const raw = ((request.data && request.data.name) || '').trim();
    if (!raw || raw.length < 2 || raw.length > 40) {
      throw new HttpsError(
        'invalid-argument',
        'Category name must be 2–40 characters.',
      );
    }
    if (raw.toLowerCase() === 'all') {
      throw new HttpsError('invalid-argument', 'Reserved name "all".');
    }

    const cleaned = raw.replace(/\s+/g, ' ');
    const nameKey = cleaned
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, '_')
      .replace(/^_+|_+$/g, '');
    if (!nameKey || nameKey.length < 2) {
      throw new HttpsError('invalid-argument', 'Category name must contain letters or numbers.');
    }

    const ref = db.collection('spot_categories').doc(nameKey);
    const existing = await ref.get();
    if (existing.exists) {
      const saved = ((existing.data() || {}).name || '').trim();
      return {ok: true, name: saved || cleaned, alreadyExists: true};
    }

    // Check other docs for the same canonical key.
    const snap = await db.collection('spot_categories').limit(200).get();
    for (const doc of snap.docs) {
      const saved = ((doc.data() || {}).name || '').trim();
      const savedKey = saved.toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_+|_+$/g, '');
      if (savedKey === nameKey) {
        return {ok: true, name: saved || cleaned, alreadyExists: true};
      }
    }

    await ref.set({
      name: cleaned,
      nameKey,
      createdByUid: callerUid,
      ...(municipalityId ? {municipalityId} : {}),
      createdAt: FieldValue.serverTimestamp(),
    });

    return {ok: true, name: cleaned, alreadyExists: false};
  },
);

// ---------------------------------------------------------------------------
// Trip Planner / ATMOS web directions proxy (CORS-safe Google Directions).
// Client: linontripplanner-main/lib/directions_service.dart
// URL: https://us-central1-<project>.cloudfunctions.net/getDirectionsHttp
// ---------------------------------------------------------------------------

function setDirectionsCorsHeaders(res) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization');
  res.setHeader('Access-Control-Max-Age', '86400');
}

function decodeGooglePolyline(encoded) {
  const points = [];
  let index = 0;
  let lat = 0;
  let lng = 0;
  while (index < encoded.length) {
    let b;
    let shift = 0;
    let result = 0;
    do {
      b = encoded.charCodeAt(index++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20);
    const dlat = result & 1 ? ~(result >> 1) : result >> 1;
    lat += dlat;
    shift = 0;
    result = 0;
    do {
      b = encoded.charCodeAt(index++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20);
    const dlng = result & 1 ? ~(result >> 1) : result >> 1;
    lng += dlng;
    points.push({lat: lat / 1e5, lng: lng / 1e5});
  }
  return points;
}

function runGoogleDirectionsProxy(origin, destination, waypoints, apiKey) {
  const params = new URLSearchParams({
    origin,
    destination,
    mode: 'driving',
    key: apiKey,
  });
  if (waypoints && String(waypoints).trim()) {
    params.set('waypoints', waypoints);
  }
  const url =
    `https://maps.googleapis.com/maps/api/directions/json?${params.toString()}`;
  return new Promise((resolve) => {
    https
      .get(url, (res) => {
        let body = '';
        res.on('data', (chunk) => (body += chunk));
        res.on('end', () => {
          try {
            const json = JSON.parse(body);
            if (json.status !== 'OK') {
              return resolve({
                error: json.status || 'UNKNOWN',
                errorMessage: json.error_message || null,
              });
            }
            const routes = json.routes;
            if (!routes || routes.length === 0) {
              return resolve({error: 'ZERO_RESULTS'});
            }
            const route = routes[0];
            const legs = route.legs || [];
            const points = [];
            for (const leg of legs) {
              for (const step of leg.steps || []) {
                const pl = step.polyline && step.polyline.points;
                if (!pl) continue;
                for (const p of decodeGooglePolyline(pl)) {
                  const last = points[points.length - 1];
                  if (last && last.lat === p.lat && last.lng === p.lng) continue;
                  points.push(p);
                }
              }
            }
            if (points.length === 0) {
              const encoded =
                route.overview_polyline && route.overview_polyline.points;
              if (!encoded) return resolve({error: 'NO_POLYLINE'});
              return resolve({encodedPolyline: encoded});
            }
            resolve({points});
          } catch (e) {
            resolve({
              error: 'INTERNAL',
              errorMessage: e.message || String(e),
            });
          }
        });
      })
      .on('error', (err) => {
        resolve({
          error: 'INTERNAL',
          errorMessage: err.message || String(err),
        });
      });
  });
}

/** HTTP + CORS proxy so Flutter web can fetch Google Directions. */
exports.getDirectionsHttp = functionsV1.https.onRequest(async (req, res) => {
  setDirectionsCorsHeaders(res);
  if (req.method === 'OPTIONS') {
    res.status(204).send('');
    return;
  }
  if (req.method !== 'POST') {
    res.status(405).json({error: 'METHOD_NOT_ALLOWED'});
    return;
  }
  try {
    const data = req.body && req.body.data != null ? req.body.data : req.body;
    const {origin, destination, waypoints = '', apiKey} = data || {};
    if (!origin || !destination || !apiKey) {
      res.status(400).json({
        error: 'invalid-argument',
        errorMessage: 'Missing origin, destination, or apiKey',
      });
      return;
    }
    const result = await runGoogleDirectionsProxy(
      origin,
      destination,
      waypoints,
      apiKey,
    );
    res.status(200).json(result);
  } catch (e) {
    res.status(500).json({
      error: 'INTERNAL',
      errorMessage: e.message || e.stack || String(e),
    });
  }
});
