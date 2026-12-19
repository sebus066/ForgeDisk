// La rosace de ForgeDisk, la même que dans l'application.
{
  let d = '';
  for (let i = 0; i <= 4600; i++) {
    const t = i / 4600 * 23 * 2 * Math.PI, r = 118 * (0.81 + 0.19 * Math.cos(t * 60 / 23));
    d += `${i ? 'L' : 'M'}${(r * Math.sin(t)).toFixed(2)} ${(-r * Math.cos(t)).toFixed(2)}`;
  }
  for (const svg of document.querySelectorAll('svg.rosace')) {
    svg.setAttribute('viewBox', '-118.5 -118.5 237 237');
    svg.innerHTML = `<path d="${d}Z" fill="none" stroke="currentColor" stroke-width="${svg.dataset.trait ?? .6}"/>`;
  }
}
