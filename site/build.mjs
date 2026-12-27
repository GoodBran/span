import { createHash } from 'node:crypto'
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

process.chdir(fileURLToPath(new URL('.', import.meta.url)))
const site = 'https://span.goodbran.com'
const repo = 'https://github.com/GoodBran/span'
const { version, sha256, system } = JSON.parse(readFileSync('release.json', 'utf8'))
if (!/^\d+\.\d+\.\d+$/.test(version) || !/^[0-9a-f]{64}$/.test(sha256) || !/^\d+\.\d+$/.test(system)) {
  throw new Error('Invalid release metadata')
}
const zip = 'Span-' + version + '-macOS-universal.zip'
const release = repo + '/releases/tag/v' + version
const download = repo + '/releases/download/v' + version + '/' + zip
// The connected mark, as drawn by Sources/Shax/Merge.swift.
const mark = 'M7.509 6.103A2.162 2.162 0 0 0 10.491 6.103A4 4 0 1 1 10.491 11.897A2.162 2.162 0 0 0 7.509 11.897A4 4 0 1 1 7.509 6.103Z'
const brand = `<a class="brand" href="/"><svg viewBox="0 0 18 18" aria-hidden="true"><path fill="currentColor" d="${mark}"/></svg>Span</a>`
const source = name => readFileSync('src/' + name + '.html', 'utf8')
const shell = source('layout')
const pages = [
  ['index', 'Span · Clash and Mihomo proxy client for Mac', 'Add your Clash subscription or server links, see where you’re connected on a map, and switch countries from the menu bar. For macOS 15 or later.'],
  ['support', 'Support · Span for Mac', 'Install Span, add a subscription, set up the Network Helper and share a connection with your other devices.'],
  ['tv', 'Use Span on Apple TV or a smart TV · Span for Mac', 'Share your Mac’s proxy connection with an Apple TV, Google TV, Samsung or LG TV. No app on the TV, just two network settings to change.', '/support/tv/'],
  ['ipv6', 'Turn off IPv6 for sharing · Span for Mac', 'Shared phone, tablet or TV not using Span? Sharing is IPv4 only. See how to check for IPv6, turn it off on your router, and when to leave it on.', '/support/ipv6/'],
  ['privacy', 'Privacy · Span for Mac', 'How Span stores profiles on your Mac and which services receive network requests.'],
  ['404', 'Page not found · Span', 'Return to Span for Mac.'],
]

// Only ship the assets listed here. Keep local exports and stale downloads out of the site.
rmSync('dist', { force: true, recursive: true })
mkdirSync('dist')
const both = name => [name + '.webp', name + '-dark.webp']
const places = ['jp', 'sg', 'hk', 'us', 'gb', 'de']
// The google file proves to Search Console that the site is ours. Keep it, or the site loses its verification.
const files = ['_headers', 'google42fd59bf5f2a8429.html', 'style.css', 'site.js', 'fonts/figtree.woff2', 'fonts/OFL.txt', 'film/span.mp4', 'film/poster.webp',
  ...['icon.png', 'share.png', 'feedtv.svg', 'feedtv-dark.svg', ...['connection', 'rules', 'panel', 'panel-off', 'panel-lost', ...places.map(p => 'map-' + p)].flatMap(both)].map(image => 'images/' + image)]
for (const path of files) cpSync('public/' + path, 'dist/' + path)
// Span reads this to find new versions. Publish the GitHub release before the site.
writeFileSync('dist/release.json', JSON.stringify({ version, sha256, system }) + '\n')
// The flags come straight from the app.
for (const place of places) cpSync(`../Sources/Shax/Artwork/Flags/${place.toUpperCase()}.svg`, `dist/images/flags/${place.toUpperCase()}.svg`)
cpSync('../Sources/Shax/Artwork/Flags/LICENSE.txt', 'dist/images/flags/LICENSE.txt')
// A new address for each change, so a cached copy never mixes with a new page.
const hash = createHash('sha256')
for (const path of ['style.css', 'site.js', 'film/span.mp4']) hash.update(readFileSync('public/' + path))
const stamp = hash.digest('hex').slice(0, 10)
// Search engines read the name, version and price from this. JSON never ends a script early once < is escaped.
const data = `<script type="application/ld+json">${JSON.stringify({
  '@context': 'https://schema.org',
  '@graph': [
    { '@type': 'WebSite', name: 'Span', alternateName: 'Span for Mac', url: site + '/' },
    {
      '@type': 'SoftwareApplication', name: 'Span', description: pages[0][2], url: site + '/', image: site + '/images/icon.png',
      applicationCategory: 'UtilitiesApplication', operatingSystem: `macOS ${parseInt(system)} or later`,
      softwareVersion: version, downloadUrl: download, releaseNotes: release,
      offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
    },
  ],
}).replaceAll('<', '\\u003c')}</script>`
// Bing’s proof that the site is ours. Keep it, or the site loses its verification.
const bing = '<meta name="msvalidate.01" content="12C09DA3BEC02718140C8BD3A8B80E7D">'
const address = (name, path) => path ?? (name === 'index' || name === '404' ? '/' : '/' + name + '/')
const listed = pages.filter(([name]) => name !== '404').map(([name, , , path]) => `  <url><loc>${site + address(name, path)}</loc></url>\n`)
writeFileSync('dist/sitemap.xml', `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${listed.join('')}</urlset>\n`)
writeFileSync('dist/robots.txt', `User-agent: *\nAllow: /\n\nSitemap: ${site}/sitemap.xml\n`)
for (const [name, title, description, place] of pages) {
  const error = name === '404'
  const path = address(name, place)
  const canonical = error ? '<meta name="robots" content="noindex">' : `<link rel="canonical" href="${site + path}">`
  const fields = { site, repo, version, release, zip, download, sha256, mark, brand, stamp, title, path, description, canonical, data: name === 'index' ? bing + '\n  ' + data : '', footer: name === 'index' ? 'closing' : 'plain' }
  const body = error ? '<h1>Page not found</h1><p><a href="/">Return to Span</a></p>' : source(name)
  const content = name === 'index' ? body : '<article class="guide">' + body + '</article>'
  const html = shell.replace('{{content}}', () => content).replace('{{closing}}', () => name === 'index' ? source('closing') : '').replace(/\{\{(\w+)\}\}/g, (_, key) => {
    if (!Object.hasOwn(fields, key)) throw new Error('Unknown variable ' + key)
    return fields[key]
  })
  mkdirSync('dist' + path, { recursive: true })
  writeFileSync('dist' + path + (error ? '404.html' : 'index.html'), html)
}
