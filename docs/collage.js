// Showcase collage.
// 1. Finds the images: first tries reading the folder directly (works when
//    previewing with `python3 -m http.server`), otherwise uses the list in
//    showcase_img/images.js (rebuilt automatically when the site deploys).
// 2. Packs them into rows that fill the full width, keeping each image's shape.
// 3. On hover, a tile grows to double size, kept inside the screen.
(function () {
  var GAP = 8;
  var IMAGE_RE = /\.(png|jpe?g|gif|webp|avif)$/i;

  function listFolder(folder) {
    return fetch(folder).then(function (r) {
      if (!r.ok) throw new Error('no listing');
      return r.text();
    }).then(function (html) {
      var doc = new DOMParser().parseFromString(html, 'text/html');
      var names = Array.prototype.map.call(doc.querySelectorAll('a[href]'), function (a) {
        return decodeURIComponent(a.getAttribute('href').split('/').pop());
      }).filter(function (n) { return IMAGE_RE.test(n); });
      if (!names.length) throw new Error('empty listing');
      return names;
    });
  }

  function getImages(folder) {
    return listFolder(folder).catch(function () {
      return window.SHOWCASE_IMAGES || [];
    }).then(function (names) {
      return Array.from(new Set(names)).sort();
    });
  }

  function layout(el) {
    var tiles = Array.prototype.slice.call(el.querySelectorAll('.tile'));
    var width = el.clientWidth;
    var target = width < 560 ? 140 : 220; // preferred row height in px
    var row = [], ratioSum = 0;
    function place(items, h) {
      items.forEach(function (t) {
        t.style.width = (t._r * h) + 'px';
        t.style.height = h + 'px';
      });
    }
    tiles.forEach(function (t) {
      row.push(t); ratioSum += t._r;
      var h = (width - GAP * (row.length - 1) - 1) / ratioSum;
      if (h <= target) { place(row, h); row = []; ratioSum = 0; }
    });
    if (row.length) place(row, Math.min(target, (width - GAP * (row.length - 1) - 1) / ratioSum));
  }

  // Grow toward the middle of the screen so the enlarged image never runs off an edge.
  function aim(tile) {
    var r = tile.getBoundingClientRect();
    var vw = document.documentElement.clientWidth, vh = window.innerHeight;
    var zoom = Math.min(2, (vw - 32) / r.width, (vh - 32) / r.height);
    zoom = Math.max(1, zoom);
    var ox = r.width * zoom > vw ? 0.5 : clamp((r.left - 16) / (vw - 32 - r.width), 0, 1);
    var oy = clamp((r.top - 16) / (vh - 32 - r.height), 0, 1);
    tile.style.setProperty('--zoom', zoom);
    tile.style.transformOrigin = (ox * 100) + '% ' + (oy * 100) + '%';
  }
  function clamp(v, a, b) { return isFinite(v) ? Math.min(b, Math.max(a, v)) : 0.5; }

  document.querySelectorAll('.collage').forEach(function (el) {
    var folder = el.getAttribute('data-folder') || 'showcase_img/';
    getImages(folder).then(function (names) {
      return Promise.all(names.map(function (name) {
        return new Promise(function (resolve) {
          var img = new Image();
          img.alt = name.replace(/\.[^.]+$/, '').replace(/[_-]+/g, ' ');
          img.onload = function () { resolve(img); };
          img.onerror = function () { resolve(null); };
          img.src = folder + encodeURIComponent(name);
        });
      }));
    }).then(function (imgs) {
      imgs.forEach(function (img) {
        if (!img) return;
        var tile = document.createElement('div');
        tile.className = 'tile';
        tile._r = img.naturalWidth / img.naturalHeight;
        tile.appendChild(img);
        tile.addEventListener('mouseenter', function () { aim(tile); });
        el.appendChild(tile);
      });
      layout(el);
      new ResizeObserver(function () { layout(el); }).observe(el);
    });
  });
})();
