// Toonily Scraper Add-on (Rhai)
// Site: https://toonily.com
//
// Built from templates/scraper-madara: the "Madara" WordPress manga theme
// (WP-Manga plugin) that a lot of manhwa/manhua readers run. Everything
// between the SITE CONFIG markers is per-site; the rest of this file is the
// template and is rewritten by `tsubaki-ext restamp`, so fix bugs in
// templates/scraper-madara/plugin.rhai and restamp, not in one copy.
//
//   Search:   /?s={q}&post_type=wp-manga&paged={n}      -> .c-tabs-item__content
//   Listing:  listing_url(order, page), by default
//             /{SERIES_DIR}/?m_orderby={order}&page={n} -> .page-item-detail
//   Series:   /{SERIES_DIR}/{slug}/ (+ legacy_series_dirs() fallbacks)
//             .post-title h1, .summary_image img, .summary__content,
//             .author-content, .artist-content, .genres-content, .post-status
//   Chapters: cheapest first, stopping at the first that yields a list:
//             1. POST {series}/ajax/chapters/       (current WP-Manga)
//             2. li.wp-manga-chapter in the series page itself
//             3. POST /wp-admin/admin-ajax.php action=manga_get_chapters
//                (older WP-Manga; needs the post id from the page)
//             4. FlareSolverr render of the series page, then of ajax/chapters
//                (Cloudflare-challenged sites, cf_heavy() only)
//   Pages:    .page-break img / .reading-content img (lazy-load attrs), then a
//             WP-manga/data URL regex, then a FlareSolverr render.
//
// Chapter numbers come from the chapter's own URL segment, never the series
// slug: slugs can carry a hash ("just-for-a-meowment-eee779bb") whose digits
// were filed as the chapter number. "side-story-N" chapters are specials
// (no number, titled "Side Story N").
//
// IDs: series id = slug; chapter id = absolute chapter URL.

// ==== SITE CONFIG (kept by `tsubaki-ext restamp`) ==========================
const SITE_ID = "toonily";
const SITE_NAME = "Toonily";
const BASE_URL = "https://toonily.com";
const SERIES_DIR = "serie";
const CONTENT_RATING = "nsfw";

/// Older series paths tried when SERIES_DIR 404s (sites that renamed it).
/// Toonily moved /webtoon/ -> /serie/ in 2026-06.
fn legacy_series_dirs() { ["webtoon", "manga"] }

/// Cloudflare challenges most requests: allow the slow FlareSolverr tiers.
/// Toonily's listing cards only exist in the rendered page.
fn cf_heavy() { true }

/// URL of one listing page. Toonily lists at /webtoons/ (the /manga/
/// listing is gone), and m_orderby=latest returns no cards, so the latest
/// listing sends no order at all.
fn listing_url(order, page) {
    let url = if page > 1 { `${BASE_URL}/webtoons/page/${page}/` } else { `${BASE_URL}/webtoons/` };
    if order != "latest" { url += `?m_orderby=${order}`; }
    url
}
// ==== END SITE CONFIG ======================================================

fn get_headers() {
    #{
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8",
        "Accept-Language": "en-US,en;q=0.5",
        "Referer": BASE_URL + "/"
    }
}

/// A Cloudflare challenge or block page instead of content.
fn is_challenge(html) {
    if html.contains("Just a moment") && html.contains("_cf_chl_opt") { return true; }
    if html.contains("challenge-platform") && html.contains("Enable JavaScript") { return true; }
    if html.contains("Attention Required") && html.contains("Cloudflare") { return true; }
    false
}

/// No usable page: empty, a stub, or a challenge.
fn is_cloudflare_page(html) {
    html == () || html.len() < 500 || is_challenge(html)
}

/// Impersonating client, then a plain client, then FlareSolverr.
fn fetch_html(url) {
    try {
        let html = http_get_with_headers(url, get_headers());
        if !is_cloudflare_page(html) { return html; }
    } catch {}
    try {
        let html = http_get_plain(url, get_headers());
        if !is_cloudflare_page(html) { return html; }
    } catch {}
    if flaresolverr_is_available() {
        let timeout = if cf_heavy() { 60000 } else { 30000 };
        try {
            let html = flaresolverr_get(url, timeout);
            if !is_cloudflare_page(html) { return html; }
        } catch {}
    }
    ""
}

/// Rendered HTML from FlareSolverr only ("" when unavailable or challenged).
fn fetch_rendered(url) {
    if !flaresolverr_is_available() { return ""; }
    try {
        let html = flaresolverr_get(url, 110000);
        if !is_cloudflare_page(html) { return html; }
    } catch {}
    ""
}

fn get_source_info() {
    #{
        id: SITE_ID,
        name: SITE_NAME,
        base_url: BASE_URL,
        language: "en",
        supported_languages: ["en"],
        requires_authentication: false,
        capability_level: "http_only",
        nsfw: CONTENT_RATING == "nsfw",
        content_types: ["manga", "manhwa", "manhua", "webtoon"]
    }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

fn series_dirs() {
    let dirs = [SERIES_DIR];
    for d in legacy_series_dirs() { if !dirs.contains(d) { dirs.push(d); } }
    for d in ["manga", "manhwa", "webtoon", "serie", "series", "comic"] {
        if !dirs.contains(d) { dirs.push(d); }
    }
    dirs
}

fn series_url(slug) { `${BASE_URL}/${SERIES_DIR}/${slug}/` }

/// Series slug from a series or chapter URL ("" when none).
fn extract_slug(url) {
    if url == () || url == "" { return ""; }
    for dir in series_dirs() {
        let marker = `/${dir}/`;
        if url.contains(marker) {
            let parts = url.split(marker);
            let slug = parts[parts.len() - 1].split("/")[0].split("?")[0].split("#")[0];
            if slug != "" { return slug; }
        }
    }
    // A bare slug, or a path whose first segment is the slug.
    let path = url;
    if path.contains("://") { path = path.split("://")[1]; let i = path.index_of("/"); path = if i >= 0 { path.sub_string(i) } else { "" }; }
    let segs = [];
    for s in path.split("?")[0].split("/") { if s != "" { segs.push(s); } }
    if segs.len() > 0 { segs[segs.len() - 1] } else { "" }
}

fn make_absolute_url(url) {
    if url == () || url == "" { return (); }
    let u = url.replace("\t", "").replace("\r", "").replace("\n", "").trim();
    if u.starts_with("http") { return u; }
    if u.starts_with("//") { return `https:${u}`; }
    if u.starts_with("/") { return `${BASE_URL}${u}`; }
    `${BASE_URL}/${u}`
}

/// Leading number (with decimals) of a string, or "".
fn extract_number(s) {
    let num = "";
    let found = false;
    for c in s.chars() {
        if c >= '0' && c <= '9' { num += c; found = true; }
        else if c == '.' && found { num += c; }
        else if found { break; }
    }
    if num.ends_with(".") { num = num.sub_string(0, num.len() - 1); }
    num
}

/// Chapter number from a URL segment or a link text ("0" when none).
fn extract_chapter_number(text) {
    let t = text.to_lower();
    for marker in ["chapter-", "chapter ", "ch-"] {
        if t.contains(marker) {
            let parts = t.split(marker);
            let n = extract_number(parts[parts.len() - 1].trim().split("/")[0].split("?")[0]);
            if n != "" { return n; }
        }
    }
    let n = extract_number(text);
    if n != "" { n } else { "0" }
}

/// Best image URL of an <img>, following the lazy-load attributes.
fn get_image_url(img) {
    for attr in ["data-src", "data-lazy-src", "data-lazy", "data-cfsrc", "src"] {
        let u = element_attr(img, attr);
        if u == () { continue; }
        u = u.replace("\t", "").replace("\r", "").replace("\n", "").trim();
        if u == "" || u.starts_with("data:") || u.contains("blank.gif") || u.contains("loading") { continue; }
        return u;
    }
    ()
}

fn is_valid_page_image(url) {
    if url == () || url == "" { return false; }
    let l = url.to_lower();
    for bad in ["logo", "icon", "avatar", "banner", "advertisement", "ads/", "blank.gif",
                "placeholder", "loading", "spinner", "gravatar", "emoji", "data:"] {
        if l.contains(bad) { return false; }
    }
    for ok in [".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif", "wp-content/uploads", "cdn", "img", "image", "chapter"] {
        if l.contains(ok) { return true; }
    }
    false
}

fn text_of_first(html, selector) {
    let els = html_select(html, selector);
    if els.len() == 0 { return ""; }
    element_text(els[0]).trim()
}

fn map_status(text) {
    let t = text.to_lower().trim();
    if t.contains("ongoing") || t.contains("publishing") || t.contains("releasing") { return "Ongoing"; }
    if t.contains("completed") || t.contains("finished") || t.contains("end") { return "Completed"; }
    if t.contains("hiatus") || t.contains("on hold") { return "Hiatus"; }
    if t.contains("cancel") || t.contains("dropped") { return "Cancelled"; }
    ()
}

/// Series cards from a Madara listing or search page.
fn parse_cards(html, item_selector) {
    let series = [];
    let seen = #{};
    let items = html_select(html, item_selector);
    if items.len() == 0 { items = html_select(html, "div.page-item-detail, div.c-tabs-item__content, div.row.c-tabs-item, div.manga"); }
    for item in items {
        let links = html_select(item, ".post-title a, h3 a, h4 a, h5 a");
        if links.len() == 0 { continue; }
        let link = links[0];
        let href = element_attr(link, "href");
        if href == () || href == "" { continue; }
        let slug = extract_slug(href);
        if slug == "" || seen.contains(slug) { continue; }
        seen[slug] = true;
        let title = element_text(link).trim();
        if title == "" { title = `${element_attr(link, "title")}`.trim(); }
        if title == "" { continue; }

        let cover = ();
        let imgs = html_select(item, ".tab-thumb img, .item-thumb img, img.img-responsive, img");
        if imgs.len() > 0 { cover = make_absolute_url(get_image_url(imgs[0])); }

        let genres = [];
        for g in html_select(item, ".mg_genres .summary-content a, .genres-content a") {
            let name = element_text(g).trim();
            if name != "" && !genres.contains(name) { genres.push(name); }
        }
        let latest = text_of_first(item, ".chapter a, .latest-chap .chapter a, .list-chapter a");
        let updated = text_of_first(item, ".post-on, .chapter-time");

        series.push(#{
            id: slug,
            title: title,
            url: make_absolute_url(href),
            cover_url: cover,
            alternate_titles: [],
            authors: [],
            artists: [],
            status: (),
            genres: genres,
            tags: [],
            description: (),
            updated_at: if updated == "" { () } else { updated },
            extra: #{ latest_chapter: if latest == "" { () } else { latest }, source_name: SITE_NAME }
        });
    }
    series
}

fn has_next_page(html, page) {
    if html_select(html, "a.next, a.nextpostslink, .nav-next a, .wp-pagenavi a.next, .nextprev a, .pagination a.next").len() > 0 {
        return true;
    }
    let next = page + 1;
    for a in html_select(html, ".wp-pagenavi a, .pagination a, nav.navigation a") {
        let h = element_attr(a, "href");
        if h != () && (h.contains(`paged=${next}`) || h.contains(`/page/${next}`) || h.contains(`page=${next}`)) { return true; }
    }
    false
}

// ---------------------------------------------------------------------------
// Listings and search
// ---------------------------------------------------------------------------

fn madara_listing(order, page) {
    let p = if page == () || page < 1 { 1 } else { page };
    let html = fetch_html(listing_url(order, p));
    // Some listings only fill their cards client-side; a rendered copy has them.
    if (html == "" || html_select(html, ".page-item-detail, div.manga").len() == 0) && cf_heavy() {
        html = fetch_rendered(listing_url(order, p));
    }
    if html == "" { return #{ series: [], has_more: false }; }
    let series = parse_cards(html, ".page-item-detail");
    let has_more = has_next_page(html, p) || series.len() >= 12;
    // A catalog walk runs until a page comes back empty (many listings page
    // with an ajax "load more" and no next link); others stop at 100 pages.
    if order == "alphabet" { has_more = series.len() > 0; }
    else if p >= 100 { has_more = false; }
    #{ series: series, has_more: has_more }
}

fn search_series(query, page, auth) {
    let p = if page == () || page < 1 { 1 } else { page };
    // WordPress matches each word as a substring; titles stored with a curly
    // apostrophe miss a straight one and vice versa, so split on quotes,
    // dashes and colons and let the remaining words match either spelling.
    let q = query.trim();
    for ch in ["’", "‘", "'", "“", "”", "\"", "–", "—", ":"] { q = q.replace(ch, " "); }
    let words = [];
    for w in q.split(" ") { if w != "" { words.push(w); } }
    let html = fetch_html(`${BASE_URL}/?s=${url_encode(words.join(" "))}&post_type=wp-manga&paged=${p}`);
    if html == "" { return #{ series: [], has_more: false, total: () }; }
    let series = parse_cards(html, "div.c-tabs-item__content");
    #{ series: series, has_more: has_next_page(html, p), total: () }
}

fn get_latest_updates(page, auth) { madara_listing("latest", page) }

fn get_popular(page, auth) { madara_listing("views", page).series }

// Full catalog sync: A-Z holds still while the crawl runs; "latest"
// reshuffles and can skip series.
fn get_catalog(page, auth) { madara_listing("alphabet", page) }

fn browse(page, category, auth) {
    let order = switch category {
        "popular" | "views" => "views",
        "trending" => "trending",
        "rating" => "rating",
        "new-manga" => "new-manga",
        "az" | "alphabetical" | "catalog" => "alphabet",
        _ => "latest"
    };
    madara_listing(order, page)
}

// ---------------------------------------------------------------------------
// Series
// ---------------------------------------------------------------------------

/// The series page for an id or URL as [html, url]; html is "" when no path
/// served it.
fn fetch_series_page(id_or_url) {
    if id_or_url.starts_with("http") {
        return [fetch_html(id_or_url), id_or_url];
    }
    // Only the configured directory and declared legacy ones: the generic
    // guesses in series_dirs() are for reading URLs, not for lookups.
    let dirs = [SERIES_DIR];
    for d in legacy_series_dirs() { dirs.push(d); }
    for dir in dirs {
        let url = `${BASE_URL}/${dir}/${id_or_url}/`;
        let html = fetch_html(url);
        if html != "" && (html.contains("post-title") || html.contains("wp-manga")) { return [html, url]; }
    }
    ["", series_url(id_or_url)]
}

/// Labelled ".post-content_item" rows ("Alternative", "Release") as a map of
/// lower-case heading -> value text.
fn info_rows(html) {
    let rows = #{};
    for item in html_select(html, ".post-content_item") {
        let h = html_select(item, ".summary-heading h5, .summary-heading h7, .summary-heading, h5");
        let c = html_select(item, ".summary-content");
        if h.len() > 0 && c.len() > 0 {
            rows[element_text(h[0]).to_lower().trim()] = element_text(c[0]).trim();
        }
    }
    rows
}

fn names_of(html, selector) {
    let out = [];
    for el in html_select(html, selector) {
        let n = element_text(el).trim().replace(",", "").trim();
        if n != "" && n != "Updating" && n != "-" && n.len() < 80 && !out.contains(n) { out.push(n); }
    }
    out
}

fn get_series(id_or_url, auth) {
    let fetched = fetch_series_page(id_or_url);
    let html = fetched[0];
    let url = fetched[1];
    if html == "" { throw `${SITE_NAME}: failed to fetch series ${id_or_url}`; }
    let slug = if id_or_url.starts_with("http") { extract_slug(id_or_url) } else { id_or_url };

    let title = text_of_first(html, ".post-title h1");
    if title == "" { title = text_of_first(html, "h1"); }
    if title == "" {
        let t = regex_find("<title>[^<]+</title>", html).replace("<title>", "").replace("</title>", "");
        for sep in [" - ", " | ", " – "] { if t.contains(sep) { t = t.split(sep)[0]; } }
        title = t.trim();
    }

    // In priority order: a combined selector returns document order, and the
    // site logo comes before the cover.
    let cover = ();
    for sel in [".summary_image img", ".tab-summary img", ".manga-page img"] {
        let covers = html_select(html, sel);
        if covers.len() > 0 { cover = make_absolute_url(get_image_url(covers[0])); break; }
    }

    let description = ();
    let parts = [];
    for p in html_select(html, ".summary__content p, .description-summary p, .manga-excerpt p") {
        let t = element_text(p).trim();
        let l = t.to_lower();
        if t.len() > 5 && !l.starts_with("show more") && !l.starts_with("show less") { parts.push(t); }
    }
    if parts.len() > 0 { description = parts.join("\n\n"); }
    else {
        let raw = text_of_first(html, ".summary__content, .description-summary");
        if raw.len() > 10 { description = raw; }
    }

    let rows = info_rows(html);
    let status = ();
    for k in rows.keys() { if k.contains("status") { status = map_status(rows[k]); } }
    if status == () {
        for el in html_select(html, ".post-status .summary-content, .summary-content") {
            let s = map_status(element_text(el));
            if s != () { status = s; break; }
        }
    }

    let alternate_titles = [];
    let year = ();
    for k in rows.keys() {
        if k.contains("alternative") || k.contains("alt name") || k.contains("other name") {
            let v = rows[k];
            if v != "" && v != "-" && v != "N/A" && !v.to_lower().contains("updating") {
                let sep = if v.contains(" / ") { " / " } else if v.contains(",") { "," } else { ";" };
                for a in v.split(sep) {
                    let t = a.trim();
                    if t != "" && t != title && !alternate_titles.contains(t) { alternate_titles.push(t); }
                }
            }
        }
        if k.contains("release") || k.contains("year") {
            let y = regex_find("(19|20)\\d{2}", rows[k]);
            if y != "" { year = y; }
        }
    }

    #{
        id: slug,
        title: title,
        alternate_titles: alternate_titles,
        description: description,
        cover_url: cover,
        authors: names_of(html, ".author-content a"),
        artists: names_of(html, ".artist-content a"),
        status: status,
        genres: names_of(html, ".genres-content a"),
        tags: [],
        year: year,
        content_rating: CONTENT_RATING,
        url: url,
        extra: #{ auto_match_metadata: true, source_name: SITE_NAME }
    }
}

// ---------------------------------------------------------------------------
// Chapters
// ---------------------------------------------------------------------------

fn has_chapter_list(html) {
    html != () && html != "" && (html.contains("wp-manga-chapter") || html.contains("listing-chapters_wrap"))
}

/// WP post id of the series, for the admin-ajax route ("" when not found).
fn find_post_id(html) {
    for pat in ["data-id=\"\\d+\"", "manga_id\\s*[:=]\\s*[\"']?\\d+", "data-post=\"\\d+\"", "postid-\\d+"] {
        let m = regex_find(pat, html);
        if m != "" { return regex_find("\\d+", m); }
    }
    ""
}

fn get_chapters(series_id, auth) {
    let url = if series_id.starts_with("http") { series_id } else { series_url(series_id) };
    if !url.ends_with("/") { url += "/"; }

    // 1. Current WP-Manga: POST {series}/ajax/chapters/ (one cheap request).
    try {
        let html = http_post_form(`${url}ajax/chapters/`, "action=manga_get_chapters");
        if has_chapter_list(html) && !is_challenge(html) {
            let list = parse_chapter_list(html, series_id);
            if list.len() > 0 { return list; }
        }
    } catch {}

    // 2. The list inline in the series page.
    let fetched = fetch_series_page(series_id);
    let page = fetched[0];
    if page != "" {
        url = fetched[1];
        if !url.ends_with("/") { url += "/"; }
        if has_chapter_list(page) {
            let list = parse_chapter_list(page, series_id);
            if list.len() > 0 { return list; }
        }
        // 3. Older WP-Manga: admin-ajax with the post id.
        let post_id = find_post_id(page);
        if post_id != "" {
            try {
                let html = http_post_form(`${BASE_URL}/wp-admin/admin-ajax.php`, `action=manga_get_chapters&manga=${post_id}`);
                if has_chapter_list(html) {
                    let list = parse_chapter_list(html, series_id);
                    if list.len() > 0 { return list; }
                }
            } catch {}
        }
    }

    // 4. Cloudflare-challenged sites: a rendered page has the injected list.
    if cf_heavy() {
        for target in [url, `${url}ajax/chapters/`] {
            let html = fetch_rendered(target);
            if has_chapter_list(html) {
                let list = parse_chapter_list(html, series_id);
                if list.len() > 0 { return list; }
            }
        }
    }
    if page == "" { throw `${SITE_NAME}: failed to fetch chapters for ${series_id}`; }
    []
}

/// Chapters (oldest first) from a page or AJAX fragment holding the list.
fn parse_chapter_list(html, series_id) {
    let chapters = [];
    let seen = #{};
    let items = html_select(html, "li.wp-manga-chapter");
    if items.len() == 0 { items = html_select(html, ".listing-chapters_wrap li, .version-chap li, ul.main li"); }

    for item in items {
        let links = html_select(item, "a");
        if links.len() == 0 { continue; }
        let href = element_attr(links[0], "href");
        if href == () || href == "" || href == "#" { continue; }
        let chapter_url = make_absolute_url(href);
        let text = element_text(links[0]).trim();

        // Number from the chapter's own path segment only (see header).
        let seg = "";
        for s in chapter_url.split("?")[0].split("/") { if s != "" { seg = s; } }

        let date = text_of_first(item, ".chapter-release-date i, .chapter-release-date, span.chapter-time");
        let published_at = if date == "" { () } else { date };

        let side = regex_find("(?i)side-?story-?\\d+(\\.\\d+)?", seg);
        if side != "" {
            let n = regex_find("\\d+(\\.\\d+)?", side);
            if seen.contains(`side-${n}`) { continue; }
            seen[`side-${n}`] = true;
            chapters.push(#{
                id: chapter_url, series_id: series_id, number: "", title: `Side Story ${n}`,
                volume: (), language: "en", scanlator: SITE_NAME, url: chapter_url,
                published_at: published_at, page_count: (), extra: #{}
            });
            continue;
        }

        let number = extract_chapter_number(seg);
        if number == "0" { number = extract_chapter_number(text); }
        if seen.contains(number) { continue; }
        seen[number] = true;

        // Title: whatever follows the number in the link text.
        let title = ();
        for sep in [" - ", ":", " – "] {
            if title == () && text.contains(sep) {
                let rest = text.sub_string(text.index_of(sep) + sep.len()).trim();
                if rest.len() > 1 { title = rest; }
            }
        }

        chapters.push(#{
            id: chapter_url,
            series_id: series_id,
            number: number,
            title: title,
            volume: (),
            language: "en",
            scanlator: SITE_NAME,
            url: chapter_url,
            published_at: published_at,
            page_count: (),
            extra: #{}
        });
    }
    // Madara lists newest first.
    chapters.reverse();
    chapters
}

// ---------------------------------------------------------------------------
// Pages
// ---------------------------------------------------------------------------

fn get_chapter_pages(chapter_id, auth) {
    let url = if chapter_id.starts_with("http") { chapter_id } else { make_absolute_url(chapter_id) };
    let html = fetch_html(url);
    let pages = if html == "" { [] } else { extract_page_images(html, url) };
    if pages.len() == 0 {
        let rendered = fetch_rendered(url);
        if rendered != "" { pages = extract_page_images(rendered, url); }
    }
    pages
}

fn page_entry(idx, url, referer) {
    #{ index: idx, url: url, headers: #{ "Referer": referer }, referer: referer }
}

fn extract_page_images(html, referer) {
    let pages = [];
    let seen = #{};
    for selector in ["div.page-break img", ".reading-content .page-break img", ".reading-content img",
                     ".read-container img", "#image-list img", "#readerarea img", ".entry-content img", ".text-left img"] {
        for img in html_select(html, selector) {
            let u = make_absolute_url(get_image_url(img));
            if u == () || !is_valid_page_image(u) || seen.contains(u) { continue; }
            seen[u] = true;
            pages.push(page_entry(pages.len(), u, referer));
        }
        if pages.len() > 0 { return pages; }
    }
    // WP-Manga's own storage path, unquoted: some themes pad src with
    // whitespace, so match the bare URL.
    for u in regex_find_all("https?://[^\"'\\s<>]+/WP-manga/data/[^\"'\\s<>]+\\.(?:jpg|jpeg|png|webp|gif|avif)", html) {
        if seen.contains(u) { continue; }
        seen[u] = true;
        pages.push(page_entry(pages.len(), u, referer));
    }
    pages
}
