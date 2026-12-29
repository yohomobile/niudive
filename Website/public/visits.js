// Google Analytics, on the real site only.
if (location.hostname === 'niudive.com') {
  window.dataLayer = [];
  window.gtag = function () { dataLayer.push(arguments); };
  gtag('js', new Date());
  gtag('config', 'G-M4SKQMTXS1');
  const script = document.createElement('script');
  script.async = true;
  script.src = 'https://www.googletagmanager.com/gtag/js?id=G-M4SKQMTXS1';
  document.head.append(script);
}
