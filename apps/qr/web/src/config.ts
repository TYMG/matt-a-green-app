// Runtime settings, fetched from /admin/config.json (written at deploy time from Terraform
// outputs by write-config.sh). Not baked into the build, so one build works for any stack.
export interface AppConfig {
  region: string;
  userPoolId: string;
  userPoolClientId: string;
  apiBase: string;
}

let cached: AppConfig | null = null;

export async function loadConfig(): Promise<AppConfig> {
  if (cached) return cached;
  const res = await fetch(`${import.meta.env.BASE_URL}config.json`, { cache: 'no-store' });
  if (!res.ok) throw new Error(`Couldn't load config.json (${res.status}). Was the deploy finished?`);
  const data = (await res.json()) as Partial<AppConfig>;
  if (!data.userPoolId || !data.userPoolClientId) throw new Error('config.json is missing the user pool settings.');
  cached = {
    region: data.region || data.userPoolId.split('_')[0],
    userPoolId: data.userPoolId,
    userPoolClientId: data.userPoolClientId,
    apiBase: data.apiBase || '/api',
  };
  return cached;
}

export function getConfig(): AppConfig {
  if (!cached) throw new Error('Config not loaded yet.');
  return cached;
}
