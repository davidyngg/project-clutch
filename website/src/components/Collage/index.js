import { useEffect, useRef, useState } from 'react';
import styles from './styles.module.css';

const GAP = 8;

// Packs images into rows that fill the full width, keeping each image's shape.
// Rows re-pack whenever the page width changes. Hovering an image grows it to
// double size, kept inside the screen.
export default function Collage({ images }) {
  const ref = useRef(null);
  const [width, setWidth] = useState(0);
  const [ratios, setRatios] = useState({});

  useEffect(() => {
    const el = ref.current;
    const ro = new ResizeObserver(() => setWidth(el.clientWidth));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  // Record each image's shape once it has loaded. The ref callback covers
  // images that finished loading before the page became interactive.
  const record = (src, el) => {
    if (!el || !el.complete || !el.naturalWidth) return;
    const ratio = el.naturalWidth / el.naturalHeight;
    setRatios((r) => (r[src] ? r : { ...r, [src]: ratio }));
  };

  // Work out each tile's size.
  const sizes = {};
  if (width) {
    const target = width < 560 ? 140 : 220; // preferred row height
    let row = [];
    let sum = 0;
    const place = (items, h) => items.forEach((img) => { sizes[img.src] = { width: ratios[img.src] * h, height: h }; });
    images.filter((img) => ratios[img.src]).forEach((img) => {
      row.push(img);
      sum += ratios[img.src];
      const h = (width - GAP * (row.length - 1) - 1) / sum;
      if (h <= target) { place(row, h); row = []; sum = 0; }
    });
    if (row.length) place(row, Math.min(target, (width - GAP * (row.length - 1) - 1) / sum));
  }

  const aim = (e) => {
    const tile = e.currentTarget;
    const r = tile.getBoundingClientRect();
    const vw = document.documentElement.clientWidth;
    const vh = window.innerHeight;
    const zoom = Math.max(1, Math.min(2, (vw - 32) / r.width, (vh - 32) / r.height));
    const clamp = (v) => (Number.isFinite(v) ? Math.min(1, Math.max(0, v)) : 0.5);
    const ox = r.width * zoom > vw ? 0.5 : clamp((r.left - 16) / (vw - 32 - r.width));
    const oy = clamp((r.top - 16) / (vh - 32 - r.height));
    tile.style.setProperty('--zoom', zoom);
    tile.style.transformOrigin = `${ox * 100}% ${oy * 100}%`;
  };

  return (
    <div ref={ref} className={styles.collage}>
      {images.map((img) => (
        <div
          key={img.src}
          className={styles.tile}
          style={sizes[img.src] || { width: 0, height: 0, visibility: 'hidden' }}
          onMouseEnter={aim}>
          <img
            src={img.src}
            alt={img.alt}
            ref={(el) => record(img.src, el)}
            onLoad={(e) => record(img.src, e.target)}
          />
        </div>
      ))}
    </div>
  );
}
