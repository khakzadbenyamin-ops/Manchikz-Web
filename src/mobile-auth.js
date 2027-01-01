import { App } from '@capacitor/app';
import { Browser } from '@capacitor/browser';
import { Capacitor } from '@capacitor/core';

const APP_CALLBACK = 'ir.manchikz.app://auth/callback';
const isNative = Capacitor.isNativePlatform();

async function handleAppUrl(url) {
  const callback = new URL(url);
  if (
    callback.protocol !== 'ir.manchikz.app:' ||
    callback.hostname !== 'auth' ||
    callback.pathname !== '/callback'
  ) return;

  const oauthError = callback.searchParams.get('error_description');
  if (oauthError) throw new Error(oauthError);
  const code = callback.searchParams.get('code');
  if (!code) {
    throw new Error('OAuth callback did not include an authorization code');
  }

  let attempts = 0;
  while (!window.supabaseClient && attempts < 150) {
    await new Promise((resolve) => setTimeout(resolve, 100));
    attempts += 1;
  }
  const client = window.supabaseClient;
  if (!client) throw new Error('Supabase client did not become ready');
  const { error } = await client.auth.exchangeCodeForSession(code);
  if (error) throw error;
  await Browser.close();
}

window.manchikzMobileAuthReady = (async () => {
  if (!isNative) return { isNative: false };

  const handleUrl = ({ url }) => {
    handleAppUrl(url).catch((error) => {
      console.error('Manchikz OAuth callback failed', error);
      if (typeof window.toast === 'function') {
        window.toast('ورود کامل نشد. دوباره تلاش کن');
      }
    });
  };
  await App.addListener('appUrlOpen', handleUrl);
  const launch = await App.getLaunchUrl();
  if (launch?.url) handleUrl(launch);

  return {
    isNative: true,
    async signIn(client) {
      const { data, error } = await client.auth.signInWithOAuth({
        provider: 'google',
        options: {
          redirectTo: APP_CALLBACK,
          skipBrowserRedirect: true
        }
      });
      if (error) throw error;
      if (!data?.url) throw new Error('Supabase did not return an OAuth URL');
      await Browser.open({ url: data.url });
    }
  };
})();
