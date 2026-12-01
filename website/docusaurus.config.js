// @ts-check
// Site settings. See https://docusaurus.io/docs/api/docusaurus-config

/** @type {import('@docusaurus/types').Config} */
const config = {
  title: 'Project Clutch',
  tagline: 'Hand tracking for Godot',
  favicon: 'img/logo.png',

  future: { v4: true },

  // GitHub Pages address: https://davidyngg.github.io/project-clutch/
  url: 'https://davidyngg.github.io',
  baseUrl: '/project-clutch/',
  organizationName: 'davidyngg',
  projectName: 'project-clutch',
  trailingSlash: false,

  onBrokenLinks: 'throw',

  i18n: { defaultLocale: 'en', locales: ['en'] },

  plugins: ['./plugins/latest-release.js'],

  presets: [
    [
      'classic',
      /** @type {import('@docusaurus/preset-classic').Options} */
      ({
        docs: {
          sidebarPath: './sidebars.js',
          // Docs are the home page: they live at the site root instead of /docs.
          routeBasePath: '/',
        },
        blog: false,
        theme: { customCss: './src/css/custom.css' },
      }),
    ],
  ],

  themeConfig:
    /** @type {import('@docusaurus/preset-classic').ThemeConfig} */
    ({
      // Always dark: black background, white text.
      colorMode: {
        defaultMode: 'dark',
        disableSwitch: true,
        respectPrefersColorScheme: false,
      },
      navbar: {
        title: 'Project Clutch',
        logo: { alt: 'Project Clutch logo', src: 'img/logo.png' },
        items: [
          { type: 'docSidebar', sidebarId: 'docs', position: 'right', label: 'Docs' },
          { to: '/download', label: 'Download', position: 'right' },
          { to: '/showcase', label: 'Showcase', position: 'right' },
        ],
      },
      // Right "On this page" list: show h2 and h3 headers.
      tableOfContents: { minHeadingLevel: 2, maxHeadingLevel: 3 },
      footer: {
        style: 'dark',
        copyright: 'Project Clutch',
      },
    }),
};

export default config;
