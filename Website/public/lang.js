// The first visit opens in the reader's language. Choosing one at the bottom of a page decides from then on.
(() => {
  const codes = ['cs', 'da', 'de', 'es', 'es-419', 'fi', 'fr', 'fr-ca', 'hi', 'id', 'it', 'ja', 'ko', 'ms', 'nb', 'nl', 'pl', 'pt-br', 'pt-pt', 'ru', 'sv', 'th', 'tr', 'uk', 'vi', 'zh-hans', 'zh-hant', 'zh-hk'];
  const find = tag => {
    const [language, ...rest] = tag.toLowerCase().split('-'), has = x => rest.includes(x);
    if (language === 'zh') return has('hk') || has('mo') ? 'zh-hk' : has('tw') || has('hant') ? 'zh-hant' : 'zh-hans';
    if (language === 'es') return !rest.length || has('es') ? 'es' : 'es-419';
    if (language === 'pt') return !rest.length || has('br') ? 'pt-br' : 'pt-pt';
    if (language === 'fr') return has('ca') ? 'fr-ca' : 'fr';
    if (language === 'no' || language === 'nn') return 'nb';
    if (language === 'in') return 'id';
    return language === 'en' || codes.includes(language) ? language : null;
  };
  let code = null;
  try { code = localStorage.getItem('language'); } catch {}
  code ??= navigator.languages.map(find).find(Boolean);
  if (codes.includes(code)) location.replace('/' + code + location.pathname + location.search + location.hash);
})();
