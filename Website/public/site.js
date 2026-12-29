// Remember a chosen language.
document.querySelector('.languages').addEventListener('click', event => {
  const link = event.target.closest('a');
  if (link) try { localStorage.setItem('language', link.lang.toLowerCase()); } catch {}
});
// The water rests while nobody sees it.
const seen = new IntersectionObserver(all => all.forEach(one => one.target.classList.toggle('awake', one.isIntersecting)));
document.querySelectorAll('.phone').forEach(phone => seen.observe(phone));
