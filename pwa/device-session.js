const catioDeviceSession = (() => {
  const key = 'catio-games-remembered-session';

  function decode(value) {
    try {
      const record = JSON.parse(value);
      return typeof record?.token === 'string' && record.token &&
        Number.isFinite(record.expires) ? record : null;
    } catch {
      return null;
    }
  }

  function read() {
    try {
      const record = decode(localStorage.getItem(key));
      if (record && record.expires > Date.now()) return record.token;
      if (record) localStorage.removeItem(key);
    } catch {
      // Sign-in still works for the current app session if persistence is blocked.
    }
    return null;
  }

  function save(token, expiry) {
    const expires = Date.parse(expiry);
    if (!Number.isFinite(expires) || expires <= Date.now()) return false;
    try {
      localStorage.setItem(key, JSON.stringify({token,expires}));
      return true;
    } catch {
      return false;
    }
  }

  function clear(token) {
    try {
      if (decode(localStorage.getItem(key))?.token === token) localStorage.removeItem(key);
    } catch {
      // Server-side sign-out still revokes the session.
    }
  }

  function changed(event, token) {
    return token && event.key === key && decode(event.oldValue)?.token === token &&
      decode(event.newValue)?.token !== token;
  }

  return {read,save,clear,changed};
})();
