// Sets the App Store screenshots under their captions.
//
//   node store_captions.js <folder with today.jpg, size.jpg, ...> <output folder> <font.woff2> <width> <height>
//
// The pictures come from the "Fauna App Store screenshots" workflow; the font is Source Serif 4 (OFL),
// the nearest free face to the one the app's headings use. Needs Playwright.
const fs = require('fs'), path = require('path');
const { chromium } = require('playwright');
const [src, out, font, W, H] = [process.argv[2], process.argv[3], process.argv[4], +process.argv[5], +process.argv[6]];

const PAGES = [
  ['today', 'One remarkable<br>animal, every day', '#FBEFE3', '#2A1A0E'],
  ['size', 'See how big it<br>really is', '#E4EEF6', '#0E2233'],
  ['map', 'Find out where<br>it lives', '#ECEBE4', '#22211A'],
  ['quiz', 'Three questions<br>unlock the next one', '#15201A', '#F4EFE2'],
  ['journal', 'Keep everyone<br>you’ve met', '#E5F2E7', '#10291A'],
  ['focus', 'Choose the animals<br>you’ll meet', '#F3EBDD', '#2A2115'],
  ['dark', 'Easy on the eyes<br>at night', '#0F1418', '#EEF2F4'],
];

const b64 = f => fs.readFileSync(f).toString('base64');
(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: W, height: H }, deviceScaleFactor: 1 });
  const u = W / 1000;                       // one unit is a thousandth of the width
  let n = 0;
  for (const [id, words, back, ink] of PAGES) {
    const shot = ['jpg', 'png'].map(x => path.join(src, `${id}.${x}`)).find(fs.existsSync);
    if (!shot) { console.log('missing', id); continue; }
    n++;
    await page.setContent(`<style>
      @font-face { font-family: S; src: url(data:font/woff2;base64,${b64(font)}); font-weight: 200 900 }
      * { margin: 0; box-sizing: border-box }
      body { width: ${W}px; height: ${H}px; overflow: hidden; background: ${back}; text-align: center }
      h1 { font: 700 ${94 * u}px/1.1 S; letter-spacing: -.018em; color: ${ink}; padding-top: ${150 * u}px }
      .phone { width: ${830 * u}px; margin: ${105 * u}px auto 0; padding: ${15 * u}px; background: #0B0B0C;
               border-radius: ${132 * u}px; box-shadow: 0 ${30 * u}px ${80 * u}px rgba(0,0,0,.22), 0 0 0 ${2.5 * u}px rgba(128,128,128,.45) }
      img { display: block; width: 100%; border-radius: ${117 * u}px }
    </style><h1>${words}</h1><div class="phone"><img src="data:image/${shot.endsWith('png') ? 'png' : 'jpeg'};base64,${b64(shot)}"></div>`);
    await page.evaluate(() => Promise.all([document.fonts.ready, ...[...document.images].map(i => i.decode())]));
    await page.screenshot({ path: path.join(out, `${n}-${id}.jpg`), type: 'jpeg', quality: 92 });
  }
  await browser.close();
  console.log(n, 'pictures');
})();
