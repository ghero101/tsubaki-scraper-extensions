// Ken Scans Scraper Add-on (Rhai)
// Scanlation group site: https://kencomics.com
//
// The site was rebuilt in late 2026: the old iken API host (api.kencomics.com)
// no longer resolves, series moved from /series/{slug} to /manga/{slug}, and
// everything now comes from a same-origin JSON API (verified 2026-12-04
// against the live site's own requests):
//
//   List/search:  GET /api/v1/manga?limit&offset&sort[&q]
//                 sort = newest | popular | rating | title | chapters;
//                 at most 50 per call; a bare JSON array of
//                 {id, title, slug, cover, status, type, genres, chapter_count}
//   Series:       GET /api/v1/manga/{slug}
//                 -> {..., description (HTML), author, artist, genres,
//                     chapters:[{id, title, chapter_number, is_locked,
//                     created_at, released_at}]}
//   Pages:        GET /api/v1/chapters/{chapterId} -> {content:[signed image URLs]}
//
// The API is only reachable from the site's own pages (Cloudflare WAF), so
// requests go through the headless browser's in-page fetch when the direct
// ones are blocked; see browser_fetch.
//
// Coin-locked chapters (is_locked) are skipped: they can't be read for free
// and show up once the group unlocks them. Novels share the catalogue and are
// dropped (no page images).
//
// IDs: series id = slug; chapter id = "{slug}|{chapterId}". Chapter ids from
// the old site ("{slug}|chapter-12") still resolve, by chapter number.

const SITE_ID = "kenscans";
const SITE_NAME = "Ken Scans";
const BASE_URL = "https://kencomics.com";
const API_URL = "https://kencomics.com/api/v1";
// (Not a const: the host only exposes string constants inside functions.)
fn page_size() { 50 }

fn get_headers() {
    #{
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Accept": "application/json, text/plain, */*",
        "Referer": BASE_URL + "/"
    }
}

/// Body of a JSON response, or "" when the fetch failed or Cloudflare
/// answered instead of the API.
fn looks_like_json(body) {
    if body == () { return false; }
    let t = body.trim();
    t.starts_with("{") || t.starts_with("[")
}

/// Fetch API URLs from inside a kencomics.com page in the headless browser
/// (extract_server.js /fetch-in-page). Cloudflare's WAF answers any direct
/// request for /api/v1 with 403, FlareSolverr included, but lets the site's
/// own same-origin fetch() through (verified 2026-12-04). Tries the host's
/// own IP first, then the residential proxy. Returns the body or "".
fn browser_fetch(url) {
    for use_proxy in [false, true] {
        let req = json_stringify(#{ page_url: BASE_URL + "/", urls: [url], use_proxy: use_proxy });
        let resp = "";
        try { resp = http_post("http://tsubaki-browser:3001/fetch-in-page", req); } catch { resp = ""; }
        if !looks_like_json(resp) { continue; }
        let data = ();
        try { data = json_parse(resp); } catch { data = (); }
        if type_of(data) != "map" || type_of(data["results"]) != "array" { continue; }
        for r in data["results"] {
            if r["status"] == 200 && looks_like_json(r["body"]) { return r["body"]; }
        }
    }
    ""
}

fn fetch(url) {
    let body = "";
    try { body = http_get_with_headers(url, get_headers()); } catch { body = ""; }
    if looks_like_json(body) { return body; }
    try { body = http_get_plain(url, get_headers()); } catch { body = ""; }
    if looks_like_json(body) { return body; }
    // Cloudflare blocks direct API requests (FlareSolverr's too): fetch it
    // from a site page in the headless browser instead.
    browser_fetch(url)
}

fn fetch_json(url) {
    let body = fetch(url);
    if body == "" { return (); }
    let data = ();
    try { data = json_parse(body); } catch { data = (); }
    data
}

fn get_source_info() {
    #{
        id: SITE_ID,
        name: SITE_NAME,
        base_url: BASE_URL,
        language: "en",
        supported_languages: ["en"],
        requires_authentication: false,
        capability_level: "http_only"
    }
}

fn str_or(v, d) {
    if v == () { return d; }
    let s = `${v}`.trim();
    if s == "" { d } else { s }
}

fn strip_html(s) {
    if s == () { return ""; }
    let t = `${s}`;
    t = t.replace("<br>", "\n").replace("<br/>", "\n").replace("<br />", "\n");
    t = t.replace("</p>", "\n\n");
    let tags = regex_find_all("<[^>]+>", t);
    for tag in tags { t = t.replace(tag, ""); }
    t.replace("&amp;", "&").replace("&quot;", "\"").replace("&#39;", "'").replace("&nbsp;", " ").trim()
}

fn map_status(raw) {
    let s = str_or(raw, "").to_lower();
    if s == "" { return (); }
    if s.contains("ongoing") { return "ongoing"; }
    if s.contains("complete") { return "completed"; }
    if s.contains("hiatus") { return "hiatus"; }
    if s.contains("drop") || s.contains("cancel") { return "cancelled"; }
    ()
}

/// Covers come wrapped in the images.weserv.nl resizer
/// (`https://images.weserv.nl/?url=ssl:storage.kencomics.com/…&we&il`);
/// return the original file on the group's storage host.
fn unwrap_cover(raw) {
    let u = str_or(raw, "");
    if u == "" { return (); }
    let i = u.index_of("?url=");
    if u.contains("images.weserv.nl") && i >= 0 {
        let inner = u.sub_string(i + 5).split("&")[0];
        if inner.starts_with("ssl:") { return "https://" + inner.sub_string(4); }
        if inner.starts_with("http") { return inner; }
        return "http://" + inner;
    }
    u
}

fn slug_of(id_or_url) {
    let s = `${id_or_url}`.trim();
    for marker in ["/manga/", "/series/"] {
        let i = s.index_of(marker);
        if i >= 0 { s = s.sub_string(i + marker.len()); break; }
    }
    s = s.split("?")[0];
    s = s.split("/")[0];
    s = s.split("|")[0];
    s
}

fn is_novel(item) {
    str_or(item["type"], "").to_lower() == "novel"
}

fn parse_item(item) {
    if type_of(item) != "map" { return (); }
    if is_novel(item) { return (); }
    let slug = str_or(item["slug"], "");
    let title = str_or(item["title"], "");
    if slug == "" || title == "" { return (); }

    let genres = [];
    if type_of(item["genres"]) == "array" {
        for g in item["genres"] {
            let name = if type_of(g) == "map" { str_or(g["name"], "") } else { str_or(g, "") };
            if name != "" && !genres.contains(name) { genres.push(name); }
        }
    }
    let authors = [];
    let a = str_or(item["author"], "");
    if a != "" { authors.push(a); }
    let artists = [];
    let r = str_or(item["artist"], "");
    if r != "" { artists.push(r); }
    let description = strip_html(item["description"]);

    #{
        id: slug,
        title: title,
        url: `${BASE_URL}/manga/${slug}`,
        cover_url: unwrap_cover(item["cover"]),
        description: if description == "" { () } else { description },
        alternate_titles: [],
        authors: authors,
        artists: artists,
        status: map_status(item["status"]),
        genres: genres,
        tags: [],
        content_rating: "suggestive",
        extra: #{ source_name: SITE_NAME, post_id: item["id"], type: item["type"] }
    }
}

fn list(page, sort, q) {
    let p = if page < 1 { 1 } else { page };
    let url = `${API_URL}/manga?limit=${page_size()}&offset=${(p - 1) * page_size()}&sort=${sort}`;
    if q != "" { url += `&q=${url_encode(q)}`; }
    let data = fetch_json(url);
    if type_of(data) == "map" && type_of(data["data"]) == "array" { data = data["data"]; }
    if type_of(data) != "array" {
        return #{ series: [], has_more: false };
    }
    let series = [];
    for item in data {
        let s = parse_item(item);
        if s != () { series.push(s); }
    }
    #{ series: series, has_more: data.len() >= page_size() }
}

fn get_latest_updates(page, auth) {
    list(page, "newest", "")
}

fn get_popular(page, auth) {
    list(page, "popular", "").series
}

// Full catalog sync: every comic on the site A-Z (sort=title holds still
// while the walk runs), 50 per page until a short page.
fn get_catalog(page, auth) {
    list(page, "title", "")
}

fn search_series(q, page, auth) {
    list(page, "newest", q.trim())
}

fn fetch_series(slug) {
    let item = fetch_json(`${API_URL}/manga/${url_encode(slug)}`);
    if type_of(item) != "map" || str_or(item["slug"], "") == "" { return (); }
    item
}

fn get_series(id_or_url, auth) {
    let slug = slug_of(id_or_url);
    let item = fetch_series(slug);
    if item == () { throw `${SITE_NAME}: series '${slug}' not found`; }
    let s = parse_item(item);
    if s == () { throw `${SITE_NAME}: '${slug}' is not a comic`; }
    s
}

fn number_str(v) {
    let n = str_or(v, "0");
    if n.ends_with(".0") { n = n.sub_string(0, n.len() - 2); }
    n
}

fn get_chapters(series_id, auth) {
    let slug = slug_of(series_id);
    let item = fetch_series(slug);
    if item == () { throw `${SITE_NAME}: series '${slug}' not found`; }
    if type_of(item["chapters"]) != "array" { return []; }

    let chapters = [];
    for ch in item["chapters"] {
        if ch["is_locked"] == true || ch["expired"] == true { continue; }
        let cid = str_or(ch["id"], "");
        if cid == "" { continue; }
        let number = number_str(ch["chapter_number"]);
        let title = str_or(ch["title"], "");
        let generic = title == "" || title.to_lower() == `chapter ${number}`;
        let c = #{
            id: `${slug}|${cid}`,
            series_id: slug,
            number: number,
            title: if generic { `Chapter ${number}` } else { `Chapter ${number}: ${title}` },
            language: "en",
            scanlator: SITE_NAME,
            url: `${BASE_URL}/manga/${slug}/chapter-${number.replace(".", "-")}`
        };
        let when = str_or(ch["released_at"], str_or(ch["created_at"], ""));
        if when != "" { c.published_at = when; }
        chapters.push(c);
    }
    chapters
}

/// The chapter's API id: numeric ids pass through; an old-site slug
/// ("chapter-12" / "chapter-12-5") is looked up by number on the series.
fn resolve_chapter_id(slug, part) {
    if regex_find("^\\d+$", part) != "" { return part; }
    let num = regex_find("\\d+(?:[.-]\\d+)?", part).replace("-", ".");
    if num == "" { return (); }
    let item = fetch_series(slug);
    if item == () || type_of(item["chapters"]) != "array" { return (); }
    for ch in item["chapters"] {
        if number_str(ch["chapter_number"]) == num { return str_or(ch["id"], ""); }
    }
    ()
}

fn get_chapter_pages(chapter_id, auth) {
    let id = `${chapter_id}`;
    let slug = "";
    let part = "";
    if id.contains("|") {
        let parts = id.split("|");
        slug = parts[0];
        part = parts[1];
    } else {
        // A chapter URL: …/manga/{slug}/chapter-N
        slug = slug_of(id);
        let segs = id.split("?")[0].split("/");
        part = segs[segs.len() - 1];
    }
    let cid = resolve_chapter_id(slug, part);
    if cid == () || cid == "" { throw `${SITE_NAME}: chapter '${id}' not found`; }

    let data = fetch_json(`${API_URL}/chapters/${cid}`);
    if type_of(data) != "map" { throw `${SITE_NAME}: could not load chapter ${cid}`; }
    if data["is_locked"] == true && type_of(data["content"]) != "array" {
        throw `${SITE_NAME}: chapter ${cid} is coin-locked`;
    }
    let pages = [];
    if type_of(data["content"]) != "array" { return pages; }
    let idx = 0;
    for u in data["content"] {
        let url = str_or(u, "");
        if url == "" { continue; }
        pages.push(#{ index: idx, url: url, headers: #{ "Referer": BASE_URL + "/" }, referer: BASE_URL + "/" });
        idx += 1;
    }
    pages
}
