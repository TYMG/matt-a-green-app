// Sign-in with Cognito: password (SRP, so the password never leaves the browser) + Google
// Authenticator. Uses amazon-cognito-identity-js (v10, no AWS SDK, no Amplify).
// Tokens live in sessionStorage: gone when the tab closes, never in localStorage.
import { CognitoAuth, sessionStorageAdapter } from 'amazon-cognito-identity-js';
import type { SignInOutput } from 'amazon-cognito-identity-js';
import type { AppConfig } from './config';

let auth: CognitoAuth | null = null;

export function initAuth(cfg: AppConfig): CognitoAuth {
  if (!auth) {
    auth = new CognitoAuth({
      userPoolId: cfg.userPoolId,
      clientId: cfg.userPoolClientId,
      region: cfg.region,
      tokenStorage: sessionStorageAdapter,
    });
  }
  return auth;
}

function a(): CognitoAuth {
  if (!auth) throw new Error('Auth not initialised.');
  return auth;
}

/** What the login screen should show next. */
export type LoginStep =
  | { kind: 'done' }
  | { kind: 'newPassword' }
  | { kind: 'totpSetup'; secret: string; uri: string }
  | { kind: 'totpCode' }
  | { kind: 'unsupported'; step: string };

async function toStep(out: SignInOutput, username: string): Promise<LoginStep> {
  if (out.isSignedIn) return { kind: 'done' };
  const next = out.nextStep;
  switch (next.signInStep) {
    case 'DONE':
      return { kind: 'done' };
    case 'CONFIRM_SIGN_IN_WITH_NEW_PASSWORD_REQUIRED':
      return { kind: 'newPassword' };
    case 'CONTINUE_SIGN_IN_WITH_TOTP_SETUP': {
      const uri = next.totpSetupDetails.getSetupUri('qr.mattagreen.com', username).toString();
      return { kind: 'totpSetup', secret: next.totpSetupDetails.sharedSecret, uri };
    }
    case 'CONTINUE_SIGN_IN_WITH_MFA_SETUP_SELECTION':
      return toStep(await a().confirmSignIn({ challengeResponse: 'TOTP' }), username);
    case 'CONTINUE_SIGN_IN_WITH_MFA_SELECTION':
      return toStep(await a().confirmSignIn({ challengeResponse: 'TOTP' }), username);
    case 'CONFIRM_SIGN_IN_WITH_TOTP_CODE':
      return { kind: 'totpCode' };
    default:
      return { kind: 'unsupported', step: next.signInStep };
  }
}

export async function signIn(username: string, password: string): Promise<LoginStep> {
  // A half-finished session from an earlier attempt would make signIn throw.
  if (await isSignedIn()) await a().signOut();
  return toStep(await a().signIn({ username: username.trim(), password }), username.trim());
}

export async function answer(response: string, username: string): Promise<LoginStep> {
  return toStep(await a().confirmSignIn({ challengeResponse: response.trim() }), username);
}

export async function setNewPassword(password: string, username: string): Promise<LoginStep> {
  return toStep(await a().confirmSignIn({ challengeResponse: password }), username);
}

export async function isSignedIn(): Promise<boolean> {
  try {
    const { tokens } = await a().fetchAuthSession();
    return !!tokens?.accessToken;
  } catch {
    return false;
  }
}

/** The access token for the API (refreshed automatically when close to expiry). */
export async function accessToken(): Promise<string | null> {
  try {
    const { tokens } = await a().fetchAuthSession();
    return tokens?.accessToken ? tokens.accessToken.toString() : null;
  } catch {
    return null;
  }
}

export async function signOut(): Promise<void> {
  await a().signOut();
}

export function errorMessage(err: unknown): string {
  if (err && typeof err === 'object' && 'message' in err) {
    const name = (err as { name?: string }).name || '';
    const msg = String((err as { message: unknown }).message);
    if (name === 'NotAuthorizedException') return 'Incorrect email or password.';
    if (name === 'CodeMismatchException') return 'That code is wrong. Try the current code from Google Authenticator.';
    if (name === 'ExpiredCodeException') return 'That code was already used or has expired. Wait for the next one.';
    if (name === 'InvalidPasswordException') return msg;
    if (name === 'SignInRestartRequiredException' || name === 'SignInException') return 'The sign-in timed out. Start again.';
    return msg;
  }
  return String(err);
}
