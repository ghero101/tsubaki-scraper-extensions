// Comix Scraper Add-on (Rhai)
// Source: comix.to
//
// 2026-06 rewrite #2. comix.to locked its ENTIRE JSON API behind a per-request
// anti-bot token (every /api/v1/* call now returns 403 {"message":"Missing
// token."}). The token is minted by obfuscated client JS and can't be
// reproduced here. So we drop the API entirely and scrape the SERVER-RENDERED
// DOM via FlareSolverr (which executes the SPA's JS, token and all):
//   Browse:   /browse?page={p}              -> .lrow cards
//   Search:   /browse?keyword={query}       -> .lrow cards  (the /search route
//                                              loads async and renders empty)
//   Detail:   /title/{hid}-{slug}           -> h1.mpage__title, og:image, .mpage__*
//   Chapters: detail DOM  /title/{slug}/{chapterId}-chapter-{num}
//   Pages:    reader is token-gated + lazy — best-effort scrape of static.comix.to
//
// Card (.lrow) shape:
//   a.lrow__poster[href=/title/{hid}-{slug}] > img(@280 thumb)
//   a.lrow__title-link > h3.lrow__title
//   .lrow__meta > .lrow__type .lrow__year .lrow__status .lrow__ch
//   p.lrow__desc
//
// Series id = the path after /title/  (e.g. "0mmlv-katlaya-rising").

// comix.to redirects every page to /user/domain-move since 2026-12 (the
// reader rendered that notice, so downloads came back NO_PAGES). The site
// lists comix.li, comix.st and comix.ws; ids are paths, so old links work.
const BASE_URL = "https://comix.li";

fn req_headers() {
    #{
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Accept": "text/html,application/xhtml+xml",
        "Referer": BASE_URL + "/"
    }
}

/// FlareSolverr-render a URL (executes the SPA's JS so cards/chapters appear).
/// Falls back to a plain fetch (SSR shell only) if FlareSolverr is unavailable.
fn render_html(url) {
    let html = "";
    if flaresolverr_is_available() {
        try { html = flaresolverr_get(url, 60000); } catch { html = ""; }
        if html != "" { return html; }
    }
    try { html = http_get_with_headers(url, req_headers()); } catch { html = ""; }
    html
}

fn get_source_info() {
    #{
        id: "comix",
        name: "Comix",
        base_url: BASE_URL,
        language: "en",
        supported_languages: ["en"],
        requires_authentication: false,
        capability_level: "browser_automation"
    }
}

/// Map comix status text to the standard vocabulary.
fn map_status(raw) {
    if raw == () { return (); }
    let s = `${raw}`.to_lower().trim();
    if s == "" { return (); }
    if s.contains("releasing") || s.contains("ongoing") { return "Ongoing"; }
    if s.contains("complete") || s.contains("finished") { return "Completed"; }
    if s.contains("hiatus") { return "Hiatus"; }
    if s.contains("cancel") || s.contains("discontin") || s.contains("dropped") { return "Cancelled"; }
    raw
}

/// Series id = the path segment after /title/ (drops a leading host/path).
fn href_to_id(href) {
    if href == () || href == "" { return ""; }
    let m = regex_find("/title/[^/\"?]+", href);
    if m != "" { return m.replace("/title/", ""); }
    href
}

fn text_of(scope, selector) {
    let els = html_select(scope, selector);
    if els.len() == 0 { return ""; }
    element_text(els[0]).trim()
}

/// Parse one .lrow card into a series map, or () to skip.
fn parse_card(card) {
    let posters = html_select(card, "a.lrow__poster");
    let href = ();
    if posters.len() > 0 { href = element_attr(posters[0], "href"); }
    if href == () {
        let tl = html_select(card, "a.lrow__title-link");
        if tl.len() > 0 { href = element_attr(tl[0], "href"); }
    }
    if href == () || !href.contains("/title/") { return (); }

    let id = href_to_id(href);
    if id == "" { return (); }

    let title = text_of(card, "h3.lrow__title, .lrow__title");
    if title == "" { return (); }

    let cover = ();
    let imgs = html_select(card, "img");
    if imgs.len() > 0 {
        let c = element_attr(imgs[0], "src");
        if c == () || c == "" { c = element_attr(imgs[0], "data-src"); }
        if c != () && c != "" { cover = c.trim(); }
    }

    let status = map_status(text_of(card, ".lrow__status"));

    let year = ();
    let ytext = text_of(card, ".lrow__year");
    if ytext != "" { let y = regex_find("\\d{4}", ytext); if y != "" { year = parse_int(y); } }

    let description = ();
    let d = text_of(card, "p.lrow__desc, .lrow__desc");
    if d != "" { description = d; }

    let url = if href.starts_with("http") { href } else { `${BASE_URL}${href}` };

    #{
        id: id,
        title: title,
        url: url,
        cover_url: cover,
        alternate_titles: [],
        authors: [],
        artists: [],
        status: status,
        genres: [],
        tags: [],
        year: year,
        description: description
    }
}

fn parse_card_list(html) {
    let series = [];
    let cards = html_select(html, ".lrow");
    for card in cards {
        let s = parse_card(card);
        if s != () { series.push(s); }
    }
    series
}

fn get_latest_updates(page, auth) {
    let p = if page < 1 { 1 } else { page };
    let html = render_html(`${BASE_URL}/browse?page=${p}`);
    let series = parse_card_list(html);
    #{ series: series, has_more: series.len() >= 12 }
}

fn get_popular(page, auth) {
    let p = if page < 1 { 1 } else { page };
    // ?sort=follows surfaces popular titles; falls back to default order.
    let html = render_html(`${BASE_URL}/browse?page=${p}&sort=follows`);
    parse_card_list(html)
}

fn search_series(query, page, auth) {
    let p = if page < 1 { 1 } else { page };
    let q = url_encode(query);
    let html = render_html(`${BASE_URL}/browse?keyword=${q}&page=${p}`);
    let series = parse_card_list(html);
    #{ series: series, has_more: series.len() >= 12, total: series.len() }
}

fn id_to_url(id_or_url) {
    let s = `${id_or_url}`;
    if s.starts_with("http") { return s; }
    let id = href_to_id(s);
    if id == "" { id = s; }
    `${BASE_URL}/title/${id}`
}

fn get_series(id_or_url, auth) {
    let url = id_to_url(id_or_url);
    let html = render_html(url);

    let title = text_of(html, "h1.mpage__title");
    if title == "" {
        let og = html_select(html, "meta[property=\"og:title\"]");
        if og.len() > 0 { let c = element_attr(og[0], "content"); if c != () { title = c.trim(); } }
    }

    let cover = ();
    let ogimg = html_select(html, "meta[property=\"og:image\"]");
    if ogimg.len() > 0 { let c = element_attr(ogimg[0], "content"); if c != () && c != "" { cover = c.trim(); } }
    if cover == () {
        let posters = html_select(html, ".mpage__poster img, .poster img");
        if posters.len() > 0 { let c = element_attr(posters[0], "src"); if c != () { cover = c.trim(); } }
    }

    let description = ();
    let d = text_of(html, ".mpage__desc, .mpage__synopsis, [class*=synopsis]");
    if d != "" { description = d; }
    if description == () {
        let ogd = html_select(html, "meta[property=\"og:description\"]");
        if ogd.len() > 0 { let c = element_attr(ogd[0], "content"); if c != () && c != "" { description = c.trim(); } }
    }

    // Genres + authors live in .mpage__detail chips keyed by /browse?genres_in / authors.
    let genres = [];
    for g in html_select(html, "a[href*=\"genres_in\"]") {
        let t = element_text(g).trim(); if t != "" { genres.push(t); }
    }
    let authors = [];
    for a in html_select(html, "a[href*=\"authors=\"]") {
        let t = element_text(a).trim(); if t != "" { authors.push(t); }
    }

    let status = map_status(text_of(html, ".mpage__badge--status, .mpage__status"));

    let year = ();
    let ytext = text_of(html, ".mpage__badge--year, .mpage__year");
    if ytext != "" { let y = regex_find("\\d{4}", ytext); if y != "" { year = parse_int(y); } }

    let id = href_to_id(url);
    if id == "" { id = `${id_or_url}`; }

    #{
        id: id,
        title: title,
        alternate_titles: [],
        description: description,
        cover_url: cover,
        authors: authors,
        artists: [],
        status: status,
        genres: genres,
        tags: [],
        year: year,
        content_rating: "suggestive",
        url: url
    }
}

fn get_chapters(series_id, auth) {
    let url = id_to_url(series_id);
    let html = render_html(url);
    if html == "" { return []; }

    let chapters = [];
    let seen = #{};
    let hrefs = regex_find_all("/title/[a-z0-9-]+/[0-9]+-chapter-[0-9.]+", html.to_lower());

    for href in hrefs {
        let id_part = regex_find("/[0-9]+-chapter-", href);
        let chapter_id = "";
        if id_part != "" { chapter_id = regex_find("[0-9]+", id_part); }
        if chapter_id == "" { continue; }
        if seen[chapter_id] != () { continue; }
        seen[chapter_id] = true;

        let num = "0";
        let num_part = regex_find("chapter-[0-9.]+", href);
        if num_part != "" { num = num_part.replace("chapter-", ""); }

        let full_path = href;
        if !full_path.starts_with("/") { full_path = `/${full_path}`; }

        chapters.push(#{
            id: full_path,
            series_id: href_to_id(url),
            number: num,
            title: `Chapter ${num}`,
            language: "en",
            url: `${BASE_URL}${full_path}`,
            extra: #{ chapter_id: chapter_id }
        });
    }
    chapters
}

/// Collect reader image URLs from rendered reader HTML.
///
/// Since 2026-11 comix serves pages from rotating hosts
/// (`https://pq4.<random>.site/hi/<token>`), no longer static.comix.to, so
/// read the `rpage-page__img` tags themselves rather than matching a host.
fn reader_images(html) {
    let urls = [];
    let tags = regex_find_all("<img[^>]*rpage-page__img[^>]*>", html);
    for tag in tags {
        let src = regex_find("src=\"(https?://[^\"]+)\"", tag);
        if src != () && src != "" {
            // Full match is `src="URL"`: drop the 5-char prefix and the quote.
            urls.push(src.sub_string(5, src.len() - 6));
        }
    }
    // Older reader markup: full-size images on static.comix.to.
    if urls.len() == 0 {
        for m in regex_find_all("static\\.comix\\.to/[A-Za-z0-9/]+/[A-Za-z0-9]+\\.(jpg|png|webp)", html) {
            if !m.contains("@") { urls.push(`https://${m}`); }
        }
    }
    urls
}

/// Render the reader in the headless browser and scroll every page slot into
/// view. The reader is lazy: a plain render (FlareSolverr) only has the first
/// three of e.g. 94 images; the rest load as their slot scrolls into view.
fn browser_reader_html(url) {
    if !browser_is_available() { return ""; }
    let id = ();
    let html = "";
    try {
        id = browser_launch();
        browser_goto(id, url);
        browser_wait_for_selector(id, ".rpage-page__img", 30000);
        let n = parse_int(browser_execute_script(id, "String(document.querySelectorAll('.rpage-page').length)"));
        for i in 1..=n {
            browser_execute_script(id, `(function(){var e=document.querySelector('.rpage-page[data-page="${i}"]');if(e)e.scrollIntoView();return 'ok';})()`);
            browser_sleep(120);
        }
        // Give the last few images time to get their src.
        let waited = 0;
        while waited < 5000 {
            let have = parse_int(browser_execute_script(id, "String(document.querySelectorAll('.rpage-page__img[src]').length)"));
            if have >= n { break; }
            browser_sleep(500);
            waited += 500;
        }
        html = browser_get_html(id);
    } catch {
        html = "";
    }
    if id != () { try { browser_close(id); } catch {} }
    html
}

fn get_chapter_pages(chapter_id, auth) {
    let url = `${chapter_id}`;
    if !url.starts_with("http") {
        if !url.starts_with("/") { url = `/${url}`; }
        url = `${BASE_URL}${url}`;
    }

    let urls = reader_images(browser_reader_html(url));
    if urls.len() == 0 {
        // No browser (or it failed): a plain render still gets the first
        // pages, which beats nothing only if it's the whole chapter, so only
        // use it when the reader has no further lazy slots.
        let html = render_html(url);
        if html == "" { return []; }
        let slots = regex_find_all("class=\"rpage-page\"", html).len();
        let found = reader_images(html);
        if slots > found.len() { return []; }
        urls = found;
    }

    let pages = [];
    let seen = #{};
    for u in urls {
        if seen[u] != () { continue; }
        seen[u] = true;
        // The reader fetches these with referrerpolicy=no-referrer; they
        // download fine without a Referer.
        pages.push(#{ index: pages.len(), url: u });
    }
    pages
}
