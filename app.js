(function () {
  var prefersReduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  var isTouch = window.matchMedia && window.matchMedia("(pointer: coarse)").matches;

  /* ---------------------------------------------------------
     1. Scroll Progress Ribbon + Navbar State
     --------------------------------------------------------- */
  var progressBar = document.getElementById("scroll-progress");
  var navbar = document.getElementById("navbar");
  var scrollTicking = false;

  function onScrollFrame() {
    scrollTicking = false;
    var y = window.scrollY || window.pageYOffset || 0;
    var maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
    var ratio = Math.min(1, Math.max(0, y / maxScroll));
    if (progressBar) {
      progressBar.style.transform = "scaleX(" + ratio.toFixed(4) + ")";
    }
    if (navbar) {
      navbar.classList.toggle("is-scrolled", y > 14);
    }
  }

  window.addEventListener(
    "scroll",
    function () {
      if (!scrollTicking) {
        scrollTicking = true;
        requestAnimationFrame(onScrollFrame);
      }
    },
    { passive: true }
  );
  onScrollFrame();

  /* ---------------------------------------------------------
     2. Choreographed Scroll Reveals
     --------------------------------------------------------- */
  var revealNodes = Array.prototype.slice.call(document.querySelectorAll("[data-reveal]"));
  if (!prefersReduced && "IntersectionObserver" in window && revealNodes.length) {
    document.documentElement.classList.add("js-reveal");
    var revealObserver = new IntersectionObserver(
      function (entries) {
        entries.forEach(function (entry) {
          if (entry.isIntersecting) {
            entry.target.classList.add("is-visible");
            revealObserver.unobserve(entry.target);
          }
        });
      },
      { threshold: 0.08, rootMargin: "0px 0px -36px 0px" }
    );
    revealNodes.forEach(function (el) {
      revealObserver.observe(el);
    });
  } else {
    revealNodes.forEach(function (el) {
      el.classList.add("is-visible");
    });
  }

  /* ---------------------------------------------------------
     3. Hero Kinetic Blur Word Morph
     --------------------------------------------------------- */
  var kineticSlot = document.getElementById("kinetic-slot");
  if (kineticSlot && !prefersReduced) {
    var words = Array.prototype.slice.call(kineticSlot.querySelectorAll(".kinetic-word"));
    var wordIdx = 0;

    setInterval(function () {
      if (document.hidden || words.length < 2) return;
      var current = words[wordIdx];
      var nextIdx = (wordIdx + 1) % words.length;
      var next = words[nextIdx];

      current.classList.remove("is-active");
      current.classList.add("is-exit");
      next.classList.remove("is-exit");
      next.classList.add("is-active");

      setTimeout(function () {
        current.classList.remove("is-exit");
      }, 650);

      wordIdx = nextIdx;
    }, 2800);
  }

  /* ---------------------------------------------------------
     4. 3D Tactile Cover Card + Specular Sheen
     --------------------------------------------------------- */
  var coverStage = document.getElementById("cover-stage");
  var coverFrame = document.getElementById("cover-frame");
  if (coverStage && coverFrame && !prefersReduced && !isTouch) {
    coverStage.addEventListener("pointermove", function (e) {
      var rect = coverStage.getBoundingClientRect();
      var px = (e.clientX - rect.left) / rect.width;
      var py = (e.clientY - rect.top) / rect.height;
      var rotY = (px - 0.5) * 11;
      var rotX = (0.5 - py) * 9;

      coverFrame.style.transform =
        "rotateX(" + rotX.toFixed(2) + "deg) rotateY(" + rotY.toFixed(2) + "deg) translateY(-4px)";
      coverFrame.style.setProperty("--sx", (px * 100).toFixed(1) + "%");
      coverFrame.style.setProperty("--sy", (py * 100).toFixed(1) + "%");
    });

    coverStage.addEventListener("pointerleave", function () {
      coverFrame.style.transform = "";
    });
  }

  /* ---------------------------------------------------------
     5. Magnetic CTA Buttons
     --------------------------------------------------------- */
  if (!prefersReduced && !isTouch) {
    var magnetBtns = Array.prototype.slice.call(document.querySelectorAll(".btn-magnetic"));
    magnetBtns.forEach(function (btn) {
      btn.addEventListener("pointermove", function (e) {
        var rect = btn.getBoundingClientRect();
        var dx = ((e.clientX - rect.left) / rect.width - 0.5) * 8;
        var dy = ((e.clientY - rect.top) / rect.height - 0.5) * 6;
        btn.style.transform = "translate3d(" + dx.toFixed(1) + "px, " + (dy - 2).toFixed(1) + "px, 0) scale(1.015)";
      });
      btn.addEventListener("pointerleave", function () {
        btn.style.transform = "";
      });
    });
  }

  /* ---------------------------------------------------------
     6. Cursor Spotlight on Bento Cards
     --------------------------------------------------------- */
  var bentoGrid = document.getElementById("bento-grid");
  if (bentoGrid && !isTouch) {
    var cards = Array.prototype.slice.call(bentoGrid.querySelectorAll(".bento-card"));
    cards.forEach(function (card) {
      card.addEventListener("pointermove", function (e) {
        var rect = card.getBoundingClientRect();
        card.style.setProperty("--mx", (e.clientX - rect.left).toFixed(1) + "px");
        card.style.setProperty("--my", (e.clientY - rect.top).toFixed(1) + "px");
      });
    });
  }

  /* ---------------------------------------------------------
     7. Interactive Live Playground (Snap + Skins + Koi ASCII)
     --------------------------------------------------------- */
  var pgStage = document.getElementById("pg-stage");
  var snapControl = document.getElementById("snap-control");
  var skinControl = document.getElementById("skin-control");
  var snapBadge = document.getElementById("pg-snap-badge");
  var windowTitle = document.getElementById("pg-window-title");
  var sessionPreview = document.getElementById("pg-session-preview");
  var sessionStatus = document.getElementById("pg-session-status");
  var activeAppEl = document.getElementById("pg-active-app");
  var sessionList = document.getElementById("pg-session-list");
  var agentCapsule = document.getElementById("pg-agent-capsule");

  var snapLabels = {
    "left-outer": "已磁吸 · 左外侧",
    "right-outer": "已磁吸 · 右外侧",
    "left-inner": "已磁吸 · 左内侧",
    "right-inner": "已磁吸 · 右内侧"
  };

  function updateSegIndicator(container) {
    if (!container) return;
    var indicator = container.querySelector(".seg-indicator");
    var activeBtn = container.querySelector(".seg-btn.is-active");
    if (!indicator || !activeBtn) return;
    indicator.style.width = activeBtn.offsetWidth + "px";
    indicator.style.transform = "translate3d(" + (activeBtn.offsetLeft - 4) + "px, 0, 0)";
  }

  function bindSegControl(container, onChange) {
    if (!container) return;
    var btns = Array.prototype.slice.call(container.querySelectorAll(".seg-btn"));
    btns.forEach(function (btn) {
      btn.addEventListener("click", function () {
        btns.forEach(function (b) {
          var active = b === btn;
          b.classList.toggle("is-active", active);
          b.setAttribute("aria-selected", active ? "true" : "false");
        });
        updateSegIndicator(container);
        onChange(btn);
      });
    });
    updateSegIndicator(container);
  }

  // Live Monochrome ASCII Koi Engine for "koi" skin
  var koiCanvas = document.getElementById("koi-canvas");
  var koiRaf = null;
  var koiRunning = false;

  function renderKoiFrame(t) {
    if (!koiRunning || !koiCanvas) return;
    var ctx = koiCanvas.getContext("2d");
    var dpr = Math.min(window.devicePixelRatio || 1, 2);
    var w = koiCanvas.clientWidth || 224;
    var h = koiCanvas.clientHeight || 316;
    if (koiCanvas.width !== Math.round(w * dpr) || koiCanvas.height !== Math.round(h * dpr)) {
      koiCanvas.width = Math.round(w * dpr);
      koiCanvas.height = Math.round(h * dpr);
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);
    ctx.font = '10px ui-monospace, "SF Mono", Menlo, monospace';
    ctx.textBaseline = "middle";

    var cols = Math.floor(w / 8);
    var rows = Math.floor(h / 11);
    var sec = t * 0.0012;

    // Two gentle swimming monochrome koi paths
    var fish = [
      { cx: 0.5 + 0.28 * Math.sin(sec * 0.9), cy: 0.38 + 0.24 * Math.cos(sec * 0.7), phase: 0 },
      { cx: 0.5 + 0.26 * Math.cos(sec * 0.8 + 1.8), cy: 0.68 + 0.18 * Math.sin(sec * 0.6 + 1.2), phase: 2.2 }
    ];

    var glyphs = " .:-=+*#%@";
    for (var r = 0; r < rows; r++) {
      var ny = r / rows;
      for (var c = 0; c < cols; c++) {
        var nx = c / cols;
        var v = 0.08 * Math.sin(nx * 10 + sec * 1.4) * Math.cos(ny * 10 - sec);
        for (var f = 0; f < fish.length; f++) {
          var dx = nx - fish[f].cx;
          var dy = (ny - fish[f].cy) * 1.35;
          var dist = Math.sqrt(dx * dx + dy * dy);
          if (dist < 0.26) {
            var body = Math.exp(-dist * dist * 58);
            var ripple = 0.16 * Math.sin(dist * 34 - sec * 4 + fish[f].phase) * Math.exp(-dist * 7);
            v += body + ripple;
          }
        }
        if (v > 0.11) {
          var idx = Math.min(glyphs.length - 1, Math.max(0, Math.floor(v * glyphs.length)));
          var ch = glyphs[idx];
          if (ch !== " ") {
            var alpha = Math.min(0.85, 0.16 + v * 0.65);
            ctx.fillStyle = "rgba(235, 240, 255, " + alpha.toFixed(2) + ")";
            ctx.fillText(ch, c * 8 + 2, r * 11 + 6);
          }
        }
      }
    }
    koiRaf = requestAnimationFrame(renderKoiFrame);
  }

  function setKoiActive(active) {
    if (active && !koiRunning) {
      koiRunning = true;
      koiRaf = requestAnimationFrame(renderKoiFrame);
    } else if (!active && koiRunning) {
      koiRunning = false;
      if (koiRaf) cancelAnimationFrame(koiRaf);
      koiRaf = null;
    }
  }

  bindSegControl(snapControl, function (btn) {
    var snap = btn.getAttribute("data-snap");
    if (pgStage && snap) {
      pgStage.setAttribute("data-snap", snap);
      if (snapBadge && snapLabels[snap]) {
        snapBadge.textContent = snapLabels[snap];
      }
    }
  });

  bindSegControl(skinControl, function (btn) {
    var skin = btn.getAttribute("data-skin");
    if (pgStage && skin) {
      pgStage.setAttribute("data-skin", skin);
      setKoiActive(skin === "koi");
    }
  });

  window.addEventListener("resize", function () {
    updateSegIndicator(snapControl);
    updateSegIndicator(skinControl);
  });

  // Session list selection in Playground
  if (sessionList) {
    var sessionItems = Array.prototype.slice.call(sessionList.querySelectorAll(".msd-item"));
    function selectSessionItem(item) {
      sessionItems.forEach(function (it) {
        it.classList.toggle("is-selected", it === item);
      });
      if (windowTitle) windowTitle.textContent = item.getAttribute("data-title") || "";
      if (sessionPreview) sessionPreview.textContent = item.getAttribute("data-preview") || "";
      if (sessionStatus) sessionStatus.textContent = item.getAttribute("data-status") || "";
    }

    sessionItems.forEach(function (item) {
      item.addEventListener("click", function () {
        selectSessionItem(item);
      });
    });

    // Bottom Agent Capsule Switcher
    if (agentCapsule) {
      var capBg = agentCapsule.querySelector(".msd-capsule-bg");
      var capTabs = Array.prototype.slice.call(agentCapsule.querySelectorAll(".msd-tab"));
      capTabs.forEach(function (tab, index) {
        tab.addEventListener("click", function () {
          capTabs.forEach(function (t) {
            t.classList.toggle("is-active", t === tab);
          });
          if (capBg) {
            capBg.style.transform = "translate3d(" + index * 100 + "%, 0, 0)";
          }
          if (activeAppEl) {
            activeAppEl.textContent = tab.getAttribute("data-agent") || "Antigravity";
          }
          if (sessionItems[index]) {
            selectSessionItem(sessionItems[index]);
          }
        });
      });
    }
  }

  /* ---------------------------------------------------------
     8. Video Chapter Seek & Active Sync
     --------------------------------------------------------- */
  var video = document.getElementById("promo-video");
  var chapterBtns = Array.prototype.slice.call(document.querySelectorAll(".chapter-card"));
  var watchBtn = document.getElementById("watch-demo-btn");

  function setActiveChapter(activeBtn) {
    chapterBtns.forEach(function (btn) {
      btn.classList.toggle("active", btn === activeBtn);
    });
  }

  if (video && chapterBtns.length) {
    chapterBtns.forEach(function (btn) {
      btn.addEventListener("click", function () {
        var seekTo = Number(btn.getAttribute("data-seek") || 0);
        setActiveChapter(btn);
        try {
          video.currentTime = seekTo;
          var playPromise = video.play();
          if (playPromise && typeof playPromise.catch === "function") {
            playPromise.catch(function () {});
          }
        } catch (err) {
          // Ignore seek error before metadata loads
        }
      });
    });

    video.addEventListener("timeupdate", function () {
      var t = video.currentTime;
      var current = chapterBtns[0];
      for (var i = 0; i < chapterBtns.length; i++) {
        var mark = Number(chapterBtns[i].getAttribute("data-seek") || 0);
        if (t >= mark - 0.3) {
          current = chapterBtns[i];
        }
      }
      setActiveChapter(current);
    });
  }

  if (watchBtn && video) {
    watchBtn.addEventListener("click", function () {
      setTimeout(function () {
        var playPromise = video.play();
        if (playPromise && typeof playPromise.catch === "function") {
          playPromise.catch(function () {});
        }
      }, 380);
    });
  }

  /* ---------------------------------------------------------
     9. Shortcut Keycap Tactile Tap + Copy Command Button
     --------------------------------------------------------- */
  var kbdItems = Array.prototype.slice.call(document.querySelectorAll("#kbd-list li"));
  kbdItems.forEach(function (li) {
    li.addEventListener("click", function () {
      li.classList.add("is-pressed");
      setTimeout(function () {
        li.classList.remove("is-pressed");
      }, 280);
    });
  });

  var copyBtn = document.getElementById("copy-build-cmd");
  if (copyBtn) {
    copyBtn.addEventListener("click", function () {
      var text = copyBtn.getAttribute("data-copy") || "";
      if (!text) return;

      function markCopied() {
        copyBtn.textContent = "已复制";
        copyBtn.classList.add("is-copied");
        setTimeout(function () {
          copyBtn.textContent = "复制命令";
          copyBtn.classList.remove("is-copied");
        }, 1600);
      }

      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(markCopied).catch(markCopied);
      } else {
        var area = document.createElement("textarea");
        area.value = text;
        area.style.position = "fixed";
        area.style.opacity = "0";
        document.body.appendChild(area);
        area.select();
        try {
          document.execCommand("copy");
        } catch (err) {
          // Ignore fallback errors
        }
        document.body.removeChild(area);
        markCopied();
      }
    });
  }
})();
