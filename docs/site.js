// Frosted masthead once scrolled; the hero window flattens as it scrolls into view;
// the main Download button points at the visitor's platform.
(() => {
  const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const head = document.querySelector(".masthead");
  const hero = document.querySelector(".window--hero");
  let ticking = false;
  const onScroll = () => {
    if (ticking) return;
    ticking = true;
    requestAnimationFrame(() => {
      head.classList.toggle("scrolled", scrollY > 24);
      if (hero && !reduce) {
        const t = Math.min(1, scrollY / 420);
        hero.style.transform = `perspective(1800px) rotateX(${10 * (1 - t)}deg) scale(${0.96 + 0.04 * t})`;
      }
      ticking = false;
    });
  };
  addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  const ua = navigator.userAgent;
  const os = /Windows/i.test(ua) ? "windows" : /Mac OS X|Macintosh/i.test(ua) ? "mac" : /Linux|X11/i.test(ua) && !/Android/i.test(ua) ? "linux" : null;
  const btn = document.getElementById("primary-dl");
  const note = document.getElementById("dl-note");
  const base = "https://github.com/isaacrowntree/reel/releases/latest/download/";
  const arm = /arm|aarch64/i.test(ua);
  if (os === "windows") { btn.textContent = "Download for Windows"; btn.href = base + (arm ? "Reel-windows-arm64.zip" : "Reel-windows-x64.zip"); note.textContent = "Free. Needs mpv.net (or mpv) and FFmpeg: see Get Reel below."; }
  else if (os === "linux") { btn.textContent = "Download for Linux"; btn.href = base + (arm ? "Reel-linux-arm64.tar.gz" : "Reel-linux-x64.tar.gz"); note.textContent = "Free. Needs mpv, FFmpeg and GTK 4: see Get Reel below."; }
  else if (os === "mac") { btn.textContent = "Get it for Mac"; btn.href = "#download"; note.textContent = "Builds from source in one command (about a minute). Plays in IINA."; }
  document.querySelector(`.platform[data-os="${os}"]`)?.classList.add("current");

  // Pause the demo video when it's off screen.
  const v = document.querySelector("video");
  if (v && "IntersectionObserver" in window) {
    if (reduce) { v.removeAttribute("autoplay"); v.pause(); v.controls = true; }
    else new IntersectionObserver(([e]) => (e.isIntersecting ? v.play().catch(() => {}) : v.pause())).observe(v);
  }
})();
