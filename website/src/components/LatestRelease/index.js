import Link from '@docusaurus/Link';
import { usePluginData } from '@docusaurus/useGlobalData';
import styles from './styles.module.css';

// The two downloads. File names must match the files attached to each release.
const DOWNLOADS = [
  {
    file: 'hand_tracking-plugin.zip',
    title: 'Plugin only',
    text: 'The Hand Tracking plugin. Unzip it into the root folder of your own Godot project.',
  },
  {
    file: 'project-clutch-playground.zip',
    title: 'Plugin + Playground',
    text: 'The whole Project Clutch Godot project, with the plugin set up and the example scenes ready to run.',
  },
];

function formatSize(bytes) {
  return bytes >= 1e6 ? `${(bytes / 1e6).toFixed(1)} MB` : `${Math.round(bytes / 1e3)} KB`;
}

function formatDate(iso) {
  return new Date(iso).toLocaleDateString('en-US', { year: 'numeric', month: 'long', day: 'numeric' });
}

export default function LatestRelease() {
  const release = usePluginData('latest-release');
  const base = `https://github.com/${release.repo}/releases`;

  return (
    <section>
      <p className={styles.version}>
        {release.tag ? (
          <>
            Latest release <strong>{release.name}</strong>
            {release.publishedAt && <> · {formatDate(release.publishedAt)}</>} ·{' '}
            <a href={release.url}>Release notes</a>
          </>
        ) : (
          <>Latest release · <a href={`${base}/latest`}>Release notes</a></>
        )}
      </p>
      <div className={styles.grid}>
        {DOWNLOADS.map((d) => {
          const asset = release.assets.find((a) => a.name === d.file);
          // /releases/latest/download/<file> always points at the newest release.
          const href = asset ? asset.url : `${base}/latest/download/${d.file}`;
          return (
            <div key={d.file} className={styles.card}>
              <h2>{d.title}</h2>
              <p>{d.text}</p>
              <a className={styles.button} href={href}>
                Download{asset && <span className={styles.size}>{formatSize(asset.size)}</span>}
              </a>
              <code className={styles.file}>{d.file}</code>
            </div>
          );
        })}
      </div>
      <p className={styles.more}>
        Not sure which one? See <Link to="/installation">Installation</Link>. Older versions are on the{' '}
        <a href={base}>releases page</a>.
      </p>
    </section>
  );
}
