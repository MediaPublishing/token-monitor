(() => {
  const titles = {
    en: 'Token Monitor for macOS | Claude, ChatGPT & Codex usage',
    de: 'Token Monitor für macOS | Claude-, ChatGPT- und Codex-Nutzung'
  };
  const descriptions = {
    en: 'Monitor Claude, ChatGPT/Codex, Gemini, Grok Bot and OpenCode Go in your Mac menu bar. Choose accounts, set alerts and see when limits reset.',
    de: 'Prüfe Claude, ChatGPT/Codex, Gemini, Grok Bot und OpenCode Go in der Mac-Menüleiste. Wähle Konten, Warnschwellen und behalte Reset-Zeiten im Blick.'
  };
  const meta = document.querySelector('meta[name="description"]');
  const buttons = document.querySelectorAll('[data-language]');

  function setLanguage(language) {
    const lang = language === 'de' ? 'de' : 'en';
    document.documentElement.lang = lang;
    document.title = titles[lang];
    meta.setAttribute('content', descriptions[lang]);
    document.querySelectorAll('[data-lang]').forEach(node => node.classList.toggle('active', node.dataset.lang === lang));
    buttons.forEach(button => button.setAttribute('aria-pressed', String(button.dataset.language === lang)));
    localStorage.setItem('token-monitor-language', lang);
  }

  buttons.forEach(button => button.addEventListener('click', () => setLanguage(button.dataset.language)));
  const saved = localStorage.getItem('token-monitor-language');
  const initial = saved || (navigator.language.toLowerCase().startsWith('de') ? 'de' : 'en');
  setLanguage(initial);
})();
