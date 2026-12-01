# Project Clutch website

Built with [Docusaurus](https://docusaurus.io). Published to GitHub Pages by
`.github/workflows/pages.yml` on every push to `main` that touches `website/`.

## Preview on your computer

Needs Node.js 20 or newer (`brew install node`).

```bash
cd website
npm install     # first time only
npm start       # opens http://localhost:3000/project-clutch/ and live-reloads as you edit
```

## Where things live

| What | Where |
| --- | --- |
| Docs pages (Markdown, also the home page) | `docs/` — one `.md` file per page, folders become sidebar groups |
| Sidebar group names and order | `docs/<folder>/_category_.json`, and `sidebar_position` at the top of each page |
| Download, Showcase pages | `src/pages/` |
| Showcase images | `static/img/showcase/` — any image dropped here appears automatically |
| Colors and top bar styling | `src/css/custom.css` |
| Site settings (title, top bar links, URL) | `docusaurus.config.js` |

## Adding a docs page

Create a `.md` file in `docs/` (or a subfolder) like this:

```md
---
sidebar_position: 3
---

# Page title

Text here. Every `##` and `###` header shows up in the right "On this page" list.
```
