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
  const phoneOS = /Android/i.test(ua) ? "android" : /iPhone|iPad|iPod/i.test(ua) ? "ios" : null;
  const os = phoneOS ? phoneOS : /Windows/i.test(ua) ? "windows" : /Mac OS X|Macintosh/i.test(ua) ? "mac" : /Linux|X11/i.test(ua) && !/Android/i.test(ua) ? "linux" : null;
  const btn = document.getElementById("primary-dl");
  const note = document.getElementById("dl-note");
  const base = "https://github.com/isaacrowntree/minicine/releases/latest/download/";
  const arm = /arm|aarch64/i.test(ua);
  if (os === "windows") { btn.textContent = "Download for Windows"; btn.href = base + (arm ? "Minicine-windows-arm64.zip" : "Minicine-windows-x64.zip"); note.textContent = "Free. Needs mpv.net (or mpv) and FFmpeg: see Get Minicine below."; }
  else if (os === "linux") { btn.textContent = "Download for Linux"; btn.href = base + (arm ? "Minicine-linux-arm64.tar.gz" : "Minicine-linux-x64.tar.gz"); note.textContent = "Free. Needs mpv, FFmpeg and GTK 4: see Get Minicine below."; }
  else if (phoneOS) { btn.textContent = phoneOS === "ios" ? "Get it for iPhone" : "Get it for Android"; btn.href = "#download"; note.textContent = "Free. Builds from source in one command: see Get Minicine below."; }
  else if (os === "mac") { btn.textContent = "Get it for Mac"; btn.href = "#download"; note.textContent = "Builds from source in one command (about a minute). Plays in IINA."; }
  document.querySelector(`.platform[data-os="${os}"]`)?.classList.add("current");

  // Tour: whichever chapter crosses the middle of the screen picks the window's screenshot.
  const steps = [...document.querySelectorAll(".step")];
  const shots = [...document.querySelectorAll(".shot")];
  const dots = [...document.querySelectorAll(".tour__dots li")];
  const tourWin = document.querySelector(".tour__window");
  if (steps.length && "IntersectionObserver" in window) {
    const show = (n) => {
      steps.forEach((s, i) => s.classList.toggle("is-on", i === n));
      shots.forEach((s, i) => s.classList.toggle("is-on", i === n));
      dots.forEach((d, i) => d.classList.toggle("is-on", i === n));
      tourWin.dataset.os = steps[n].dataset.os;
      document.querySelector(".tour__glow").style.backgroundColor = steps[n].dataset.glow;
    };
    const io = new IntersectionObserver((es) => es.forEach((e) => e.isIntersecting && show(+e.target.dataset.step)),
      { rootMargin: "-45% 0px -45% 0px" });
    steps.forEach((s) => io.observe(s));
  }

  // Videos play only while on screen (and the tour's only while its chapter is showing); Reduce Motion keeps them still.
  document.querySelectorAll("video").forEach((v) => {
    if (reduce) { v.controls = true; return; }
    if (!("IntersectionObserver" in window)) return;
    new IntersectionObserver(([e]) => {
      const live = e.isIntersecting && (!v.classList.contains("shot") || v.classList.contains("is-on"));
      live ? v.play().catch(() => {}) : v.pause();
    }).observe(v);
  });
  if (!reduce) new MutationObserver(() => shots.forEach((v) => v.tagName === "VIDEO" && (v.classList.contains("is-on") ? v.play().catch(() => {}) : v.pause())))
    .observe(document.querySelector(".tour__shots") || document.body, { subtree: true, attributes: true, attributeFilter: ["class"] });
})();
