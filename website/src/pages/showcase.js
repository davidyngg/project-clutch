import Layout from '@theme/Layout';
import Collage from '@site/src/components/Collage';

// Every image in static/img/showcase/ is picked up automatically, sorted by
// file name. Drop a new image in that folder and it appears on the page.
const ctx = require.context('../../static/img/showcase', false, /\.(png|jpe?g|gif|webp|avif)$/i);
const images = ctx.keys().sort().map((key) => ({
  src: ctx(key).default ?? ctx(key),
  alt: key.replace(/^\.\//, '').replace(/\.[^.]+$/, '').replace(/[_-]+/g, ' '),
}));

export default function Showcase() {
  return (
    <Layout title="Showcase">
      <main className="page-wrap">
        <h1>Showcase</h1>
        <Collage images={images} />
      </main>
    </Layout>
  );
}
