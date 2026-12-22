// Magus Manga Scraper Add-on (Rhai)
// Scanlation group site: https://magustoon.org
//
// Magus left the iken CMS in late 2026 (api.magustoon.org/api/query now 404s)
// for an Angular site on a REST API at api.magustoon.org/api/v1 (verified
// 2026-12-22 against the site's own requests):
//
//   List:     GET {API}/series?page&perPage&sort   sort = latest | newest |
//             popular | alphabetical  -> {data:[{id, slug, title,
//             alternativeTitles, cover, type, status}], totalItems,
//             totalPages, current, next}
//   Search:   GET {API}/series/search?q&page&perPage   (same shape)
//   Series:   GET {API}/series/{slug} -> {..., description (HTML), author,
//             artist, genres:[{name}], releaseDate}
//   Chapters: GET {API}/series/{slug}/chapters?page&perPage (newest first,
//             up to 100 per page) -> {data:[{slug, number, title, isFree,
//             requiresPurchase, createdAt}], next}
//   Pages:    GET {API}/series/{slug}/chapters/{chapterSlug}
//             -> {images:[{url, order}], requiresPurchase}
//
// Coin-priced chapters (requiresPurchase) are skipped: they can't be read for
// free and show up once they become free. Novels share the catalogue and are
// dropped (no page images).
//
// IDs are unchanged from the iken version: series id = slug; chapter id =
// "{seriesSlug}|{chapterSlug}".

const SITE_ID = "magusmanga";
const SITE_NAME = "Magus Manga";
const BASE_URL = "https://magustoon.org";
const API_URL = "https://api.magustoon.org/api/v1";
// (Not consts: the host only exposes string constants inside functions.)
fn per_page() { 24 }
fn chapters_per_page() { 100 }

fn get_headers() {
    #{
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Accept": "application/json, text/plain, */*",
        "Referer": BASE_URL + "/"
    }
}

fn fetch_json(url) {
    let body = "";
    try { body = http_get_with_headers(url, get_headers()); } catch { body = ""; }
    if body == () || body == "" {
        try { body = http_get_plain(url, get_headers()); } catch { body = ""; }
    }
    if body == () || body == "" { return (); }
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
    for tag in regex_find_all("<[^>]+>", t) { t = t.replace(tag, ""); }
    t.replace("&amp;", "&").replace("&quot;", "\"").replace("&#39;", "'").replace("&nbsp;", " ").trim()
}

fn map_status(raw) {
    let s = str_or(raw, "").to_lower();
    if s.contains("ongoing") { return "ongoing"; }
    if s.contains("complete") { return "completed"; }
    if s.contains("hiatus") { return "hiatus"; }
    if s.contains("drop") || s.contains("cancel") { return "cancelled"; }
    ()
}

fn slug_of(id_or_url) {
    let s = `${id_or_url}`.trim();
    let i = s.index_of("/series/");
    if i >= 0 { s = s.sub_string(i + 8); }
    s.split("?")[0].split("/")[0].split("|")[0]
}

/// Series map from a list item or the detail object; () for novels.
fn parse_item(item) {
    if type_of(item) != "map" { return (); }
    if str_or(item["type"], "").to_upper() == "NOVEL" { return (); }
    let slug = str_or(item["slug"], "");
    let title = str_or(item["title"], "");
    if slug == "" || title == "" { return (); }

    let alt = [];
    let raw_alt = item["alternativeTitles"];
    if type_of(raw_alt) == "string" {
        for p in raw_alt.split(",") { let t = p.trim(); if t != "" && t != title { alt.push(t); } }
    } else if type_of(raw_alt) == "array" {
        for p in raw_alt { let t = str_or(p, ""); if t != "" && t != title { alt.push(t); } }
    }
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
    let year = ();
    let y = regex_find("(19|20)\\d\\d", str_or(item["releaseDate"], ""));
    if y != "" { year = parse_int(y); }
    let description = strip_html(item["description"]);

    #{
        id: slug,
        title: title,
        url: `${BASE_URL}/series/${slug}`,
        cover_url: item["cover"],
        description: if description == "" { () } else { description },
        alternate_titles: alt,
        authors: authors,
        artists: artists,
        status: map_status(item["status"]),
        genres: genres,
        tags: [],
        year: year,
        content_rating: "suggestive",
        extra: #{ source_name: SITE_NAME, post_id: item["id"], type: item["type"] }
    }
}

/// One page of a list endpoint as {series, has_more}.
fn list(url) {
    let data = fetch_json(url);
    if type_of(data) != "map" || type_of(data["data"]) != "array" {
        return #{ series: [], has_more: false };
    }
    let series = [];
    for item in data["data"] {
        let s = parse_item(item);
        if s != () { series.push(s); }
    }
    #{ series: series, has_more: data["next"] != () }
}

fn page_of(page) { if page < 1 { 1 } else { page } }

fn get_latest_updates(page, auth) {
    list(`${API_URL}/series?page=${page_of(page)}&perPage=${per_page()}&sort=latest`)
}

fn get_popular(page, auth) {
    list(`${API_URL}/series?page=${page_of(page)}&perPage=${per_page()}&sort=popular`).series
}

// Full catalog sync: alphabetical is the one stable order.
fn get_catalog(page, auth) {
    list(`${API_URL}/series?page=${page_of(page)}&perPage=${per_page()}&sort=alphabetical`)
}

fn search_series(q, page, auth) {
    let r = list(`${API_URL}/series/search?q=${url_encode(q.trim())}&page=${page_of(page)}&perPage=${per_page()}`);
    #{ series: r.series, has_more: r.has_more, total: () }
}

fn get_series(id_or_url, auth) {
    let slug = slug_of(id_or_url);
    let item = fetch_json(`${API_URL}/series/${url_encode(slug)}`);
    if type_of(item) != "map" || item["slug"] == () { throw `${SITE_NAME}: series '${slug}' not found`; }
    let s = parse_item(item);
    if s == () { throw `${SITE_NAME}: '${slug}' is not a comic`; }
    s
}

fn get_chapters(series_id, auth) {
    let slug = slug_of(series_id);
    let chapters = [];
    let page = 1;
    while page <= 50 {
        let data = fetch_json(`${API_URL}/series/${url_encode(slug)}/chapters?page=${page}&perPage=${chapters_per_page()}`);
        if type_of(data) != "map" || type_of(data["data"]) != "array" {
            if page == 1 { throw `${SITE_NAME}: no chapter list for '${slug}'`; }
            break;
        }
        for ch in data["data"] {
            if ch["requiresPurchase"] == true { continue; }
            if ch["publishStatus"] != () && str_or(ch["publishStatus"], "PUBLIC") != "PUBLIC" { continue; }
            let ch_slug = str_or(ch["slug"], "");
            if ch_slug == "" { continue; }
            let number = str_or(ch["number"], "0");
            if number.ends_with(".0") { number = number.sub_string(0, number.len() - 2); }
            let title = str_or(ch["title"], "");
            let c = #{
                id: `${slug}|${ch_slug}`,
                series_id: slug,
                number: number,
                title: if title == "" { `Chapter ${number}` } else { `Chapter ${number}: ${title}` },
                language: "en",
                scanlator: SITE_NAME,
                url: `${BASE_URL}/series/${slug}/${ch_slug}`
            };
            if ch["createdAt"] != () { c.published_at = ch["createdAt"]; }
            chapters.push(c);
        }
        if data["next"] == () { break; }
        page += 1;
    }
    chapters
}

fn get_chapter_pages(chapter_id, auth) {
    let id = `${chapter_id}`;
    let slug = "";
    let ch_slug = "";
    if id.contains("|") {
        let parts = id.split("|");
        slug = parts[0];
        ch_slug = parts[1];
    } else {
        let i = id.index_of("/series/");
        if i < 0 { throw `${SITE_NAME}: bad chapter id ${id}`; }
        let parts = id.sub_string(i + 8).split("/");
        slug = parts[0];
        if parts.len() > 1 { ch_slug = parts[1]; }
    }
    let data = fetch_json(`${API_URL}/series/${url_encode(slug)}/chapters/${url_encode(ch_slug)}`);
    if type_of(data) != "map" { throw `${SITE_NAME}: could not load chapter ${slug}/${ch_slug}`; }
    if data["requiresPurchase"] == true { throw `${SITE_NAME}: chapter ${ch_slug} is coin-locked`; }
    let images = data["images"];
    if type_of(images) != "array" { return []; }
    let pages = [];
    let idx = 0;
    for img in images {
        let u = if type_of(img) == "map" { str_or(img["url"], "") } else { str_or(img, "") };
        if u == "" { continue; }
        pages.push(#{ index: idx, url: u, headers: #{ "Referer": BASE_URL + "/" }, referer: BASE_URL + "/" });
        idx += 1;
    }
    pages
}
