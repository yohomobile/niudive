# NiuDive website

A static site: a home page, a privacy page and a not-found page, each in 29 languages. No framework and nothing to install, only Python 3.

- `text/<language>.json` holds the words. `text/en.json` is the original.
- `src/*.html` holds the pages. `{{key}}` is a text from `text/`, `{{@English}}` is one the app already has in `iOS/App/Localizable.xcstrings`, so the drawn phones always say what the app says.
- `public/` is what gets served. `site.css`, the scripts and the pictures are edited there. The pages and `sitemap.xml` are written by the build, so don't edit those by hand.

```sh
python3 Website/build.py            # write the pages
python3 Website/build.py --serve    # write them and preview at http://localhost:8916
bash Website/verify.sh              # check them
```

The check fails on pages that are out of date, missing texts, links or bold words lost in translation, broken links, anything the content security policy blocks, and shared files over 700 KB.

The English page sends a first-time visitor to their own language if there is one. The choice in the footer is remembered in the browser. Visits are counted with Google Analytics on niudive.com only.

`_headers` and `_redirects` are for Cloudflare Pages: publish the `public` folder as it is, and only when a release is authorized. `firebase.json`, `firestore.rules`, `legacy.sha256` and `public/updates` belong to the original Mobile Dive site. `bash Website/verify.sh --legacy` restores its last desktop update, pinned by hash.
