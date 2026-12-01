// Public application server key for the Catio Games push service.
const catioTurnPushKey = 'BC5QhrjWpmQA7p067OjDCSMwXUpY0Xg-gVu9z27xj_f3ihCU52IURG10z6M7SVN2Z_pQ9qmf7Zuy0GQHFMwEKlk';

const catioTurnPush = (() => {
  const supported = Boolean(catioTurnPushKey && 'Notification' in window &&
    'serviceWorker' in navigator && 'PushManager' in window);

  async function change(enable, request) {
    if (!supported) throw Error('Turn notifications are unavailable on this device.');
    if (enable && await Notification.requestPermission() !== 'granted') {
      throw Error('Allow notifications in your device settings and try again.');
    }
    const registration = await navigator.serviceWorker.getRegistration('/');
    if (!registration?.active) throw Error('Reload Catio Games and try again.');
    let subscription = await registration.pushManager.getSubscription();
    if (!enable) {
      if (subscription) {
        await request('disable', {endpoint:subscription.endpoint});
        await subscription.unsubscribe();
      }
      return;
    }

    const existing = Boolean(subscription);
    subscription ??= await registration.pushManager.subscribe({
      userVisibleOnly:true,
      applicationServerKey:catioTurnPushKey,
    });
    try {
      const {endpoint,keys} = subscription.toJSON();
      await request('enable',{endpoint,p256dh:keys.p256dh,auth:keys.auth});
    } catch (error) {
      if (!existing) await subscription.unsubscribe().catch(() => {});
      throw error;
    }
  }

  async function currentSubscription() {
    const registration = await navigator.serviceWorker.getRegistration('/');
    return registration?.pushManager.getSubscription();
  }

  async function status(request) {
    const permission = Notification.permission;
    if (permission !== 'granted') return {permission,enabled:false};
    const subscription = await currentSubscription();
    if (!subscription) return {permission,enabled:false};
    return {permission, ...await request('status',{endpoint:subscription.endpoint})};
  }

  async function test(request) {
    const subscription = await currentSubscription();
    if (Notification.permission !== 'granted' || !subscription) {
      throw Error('Enable notifications on this device first.');
    }
    return request('test',{endpoint:subscription.endpoint});
  }

  return {supported,change,status,test};
})();
