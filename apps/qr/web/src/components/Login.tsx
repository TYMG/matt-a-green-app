import { useState, type FormEvent } from 'react';
import { answer, errorMessage, setNewPassword, signIn, type LoginStep } from '../auth';
import { plainQrDataUri } from '../qr';

// Handles every step Matt can hit:
//   sign-in (email + password)
//   first sign-in: choose a new password (NEW_PASSWORD_REQUIRED)
//   first sign-in: add the account to Google Authenticator (MFA_SETUP) and confirm a code
//   every sign-in after that: 6-digit code (SOFTWARE_TOKEN_MFA)
export default function Login({ onSignedIn }: { onSignedIn: () => void }) {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [newPw, setNewPw] = useState('');
  const [newPw2, setNewPw2] = useState('');
  const [code, setCode] = useState('');
  const [step, setStep] = useState<LoginStep | { kind: 'signin' }>({ kind: 'signin' });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [showSecret, setShowSecret] = useState(false);

  async function run(fn: () => Promise<LoginStep>) {
    setBusy(true);
    setError('');
    try {
      const next = await fn();
      setCode('');
      if (next.kind === 'done') {
        setPassword('');
        setNewPw('');
        setNewPw2('');
        onSignedIn();
      } else if (next.kind === 'unsupported') {
        setError(`Cognito asked for a sign-in step this app doesn't handle (${next.step}).`);
        setStep({ kind: 'signin' });
      } else {
        setStep(next);
      }
    } catch (err) {
      setError(errorMessage(err));
      const name = (err as { name?: string })?.name;
      if (name === 'SignInRestartRequiredException' || name === 'SignInException' || name === 'NotAuthorizedException') {
        setStep({ kind: 'signin' });
      }
    } finally {
      setBusy(false);
    }
  }

  const submit = (fn: () => Promise<LoginStep>) => (e: FormEvent) => {
    e.preventDefault();
    if (!busy) run(fn);
  };

  return (
    <main className="page narrow">
      <h1>qr.mattagreen.com</h1>
      {error && <p className="error" role="alert">{error}</p>}

      {step.kind === 'signin' && (
        <form onSubmit={submit(() => signIn(email, password))}>
          <label>Email<input type="email" autoComplete="username" value={email} onChange={(e) => setEmail(e.target.value)} required /></label>
          <label>Password<input type="password" autoComplete="current-password" value={password} onChange={(e) => setPassword(e.target.value)} required /></label>
          <button disabled={busy}>Sign in</button>
        </form>
      )}

      {step.kind === 'newPassword' && (
        <form onSubmit={submit(async () => {
          if (newPw !== newPw2) throw new Error("The two passwords don't match.");
          return setNewPassword(newPw, email);
        })}>
          <p>First sign-in: choose your own password. At least 14 characters with upper and lower case letters, a number and a symbol.</p>
          <label>New password<input type="password" autoComplete="new-password" minLength={14} value={newPw} onChange={(e) => setNewPw(e.target.value)} required /></label>
          <label>Again<input type="password" autoComplete="new-password" minLength={14} value={newPw2} onChange={(e) => setNewPw2(e.target.value)} required /></label>
          <button disabled={busy}>Set password</button>
        </form>
      )}

      {step.kind === 'totpSetup' && (
        <form onSubmit={submit(() => answer(code, email))}>
          <p>Set up Google Authenticator: open the app, tap <b>+</b>, <b>Scan a QR code</b>, and scan this. Then type the 6-digit code it shows.</p>
          <img className="totp" src={plainQrDataUri(step.uri)} alt="Authenticator setup QR code" width={220} height={220} />
          <p>
            <button type="button" className="link" onClick={() => setShowSecret((s) => !s)}>
              {showSecret ? 'Hide' : "Can't scan? Show the setup key"}
            </button>
          </p>
          {showSecret && <p><code className="secret">{step.secret.replace(/(.{4})/g, '$1 ').trim()}</code></p>}
          <label>6-digit code<input inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} value={code} onChange={(e) => setCode(e.target.value)} required /></label>
          <button disabled={busy}>Verify</button>
        </form>
      )}

      {step.kind === 'totpCode' && (
        <form onSubmit={submit(() => answer(code, email))}>
          <p>Enter the 6-digit code from Google Authenticator.</p>
          <label>Code<input inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} autoFocus value={code} onChange={(e) => setCode(e.target.value)} required /></label>
          <button disabled={busy}>Verify</button>
        </form>
      )}
    </main>
  );
}
