if ('serviceWorker' in navigator) {
  navigator.serviceWorker.register('/sw.js').catch(error => {
    console.warn('Offline page setup failed.', error);
  });
}

const versionFooter = document.getElementById('app-version');
if (versionFooter) {
  const running = versionFooter.dataset.version;
  const status = document.getElementById('deployed-version');
  const check = document.getElementById('check-version');
  const apply = document.getElementById('apply-version');
  async function checkVersion() {
    if (check.disabled || document.hidden) return;
    check.disabled = true;
    try {
      const response = await fetch('/version.json', {cache: 'no-store'});
      if (!response.ok) throw new Error('Version unavailable');
      const {version} = await response.json();
      if (!/^[a-f0-9]{12}$/.test(version)) throw new Error('Invalid version');
      apply.hidden = version === running;
      status.textContent = 'Deployed ' + version + (apply.hidden ? ' · Up to date' : ' · Update available');
    } catch {
      status.textContent = 'Could not check deployed version';
    } finally {
      check.disabled = false;
    }
  }
  apply.addEventListener('click', () => location.reload());
  check.addEventListener('click', checkVersion);
  document.addEventListener('visibilitychange', checkVersion);
  window.addEventListener('online', checkVersion);
  window.setInterval(checkVersion, 300000);
  void checkVersion();
}
