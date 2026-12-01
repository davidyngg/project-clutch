// Reads the newest GitHub release while the site builds, so the Download page
// always shows the current version. The deploy workflow rebuilds the site
// every time a release is published.
// If GitHub can't be reached (for example offline with `npm start`), the page
// still works: it just shows the "latest" download links without a version.

const REPO = 'davidyngg/project-clutch';

module.exports = function latestReleasePlugin() {
  return {
    name: 'latest-release',
    async loadContent() {
      const url = process.env.LATEST_RELEASE_URL || `https://api.github.com/repos/${REPO}/releases/latest`;
      const headers = { Accept: 'application/vnd.github+json', 'User-Agent': 'project-clutch-site' };
      if (process.env.GITHUB_TOKEN) headers.Authorization = `Bearer ${process.env.GITHUB_TOKEN}`;
      try {
        const res = await fetch(url, { headers, signal: AbortSignal.timeout(10000) });
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        const r = await res.json();
        return {
          repo: REPO,
          tag: r.tag_name,
          name: r.name || r.tag_name,
          publishedAt: r.published_at,
          url: r.html_url,
          assets: (r.assets || []).map((a) => ({ name: a.name, size: a.size, url: a.browser_download_url })),
        };
      } catch (err) {
        console.warn(`[latest-release] Could not read the latest release (${err.message}). Showing generic download links.`);
        return { repo: REPO, tag: null, assets: [] };
      }
    },
    async contentLoaded({ content, actions }) {
      actions.setGlobalData(content);
    },
  };
};
