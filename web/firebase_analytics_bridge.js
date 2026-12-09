// Analytics is optional and must not participate in authentication setup.
let analyticsReady;
globalThis.elpAnalyticsLog = async (event) => {
  try {
    if (!analyticsReady) {
      analyticsReady = (async () => {
        const { getApp } = await import('https://www.gstatic.com/firebasejs/13.4.0/firebase-app.js');
        const app = getApp('elp-web-auth');
        if (app.options.projectId !== 'english-learning-player-auth' ||
            app.options.appId !== '1:577523898008:web:f87851f61f5b082ca2a2ed') {
          return null;
        }
        const sdk = await import('https://www.gstatic.com/firebasejs/13.4.0/firebase-analytics.js');
        if (!(await sdk.isSupported())) return null;
        return { sdk, analytics: sdk.getAnalytics(app) };
      })();
    }
    const result = await analyticsReady;
    if (!result) return false;
    result.sdk.logEvent(result.analytics, event);
    return true;
  } catch (_) {
    analyticsReady = undefined;
    return false;
  }
};
