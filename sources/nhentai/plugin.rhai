// nhentai Scraper Add-on (Rhai) — JSON API v2
// =============================================================================
// WARNING: This addon provides access to EXPLICIT adult content.
// Users MUST be 18+ years old to use this addon.
//
// Late 2026 nhentai replaced its server-rendered pages with a JavaScript app:
// the HTML is now an ~12 KB shell with no gallery cards and no title, so the
// old HTML scraper found nothing (prod 2026-12-05: "FlareSolverr fetched
// https://nhentai.net/?page=1 (HTTP 200, 11872 bytes, title \"\")").
// The app reads a public JSON API, documented at https://nhentai.net/api/v2/docs
// (verified 2026-12-05). Unlike the old /api/*, it answers datacenter IPs with
// no Cloudflare challenge, so it is fetched directly; FlareSolverr (through the
// residential proxy, manifest requires_proxy) is only the fallback.
//
//   List (newest first): GET /api/v2/galleries?page&per_page   (per_page <= 100)
//       -> {result:[{id, media_id, english_title, japanese_title, thumbnail,
//                    num_pages, tag_ids, ...}], num_pages, per_page, total}
//   Search:              GET /api/v2/search?query&sort&page    (25 per page)
//       sort = date | popular | popular-today | popular-week | popular-month
//   Popular:             GET /api/v2/galleries/popular -> bare array
//   Gallery:             GET /api/v2/galleries/{id}
//       -> {id, media_id, title:{english, japanese, pretty}, cover:{path},
//           thumbnail:{path}, upload_date (unix s), tags:[{type, name}],
//           num_pages, pages:[{number, path, width, height}]}
//   Images:              {i,t}.nhentai.net/{path}  (paths start "galleries/")
// =============================================================================

const BASE_URL = "https://nhentai.net";
const API_URL = "https://nhentai.net/api/v2";
const IMAGE_HOST = "https://i.nhentai.net";
const THUMB_HOST = "https://t.nhentai.net";

// Catalog walks stop after this many pages of 100 (newest first). The whole
// site is ~666k galleries; walking it all would add that many browse-cache rows.
fn catalog_max_pages() { 100 }
fn catalog_page_size() { 100 }

// ── Helpers ─────────────────────────────────────────────────────────────────

fn get_headers() {
    #{
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Accept": "application/json, text/plain, */*",
        "Referer": BASE_URL + "/"
    }
}

fn looks_like_json(body) {
    if body == () { return false; }
    let t = `${body}`.trim();
    t.starts_with("{") || t.starts_with("[")
}

/// FlareSolverr renders JSON inside Chrome's viewer page (<pre>…</pre>).
fn json_from_rendered(html) {
    let i = html.index_of("<pre");
    if i < 0 { return html; }
    let rest = html.sub_string(i);
    let gt = rest.index_of(">");
    if gt < 0 { return html; }
    let body = rest.sub_string(gt + 1);
    let end = body.index_of("</pre>");
    if end >= 0 { body = body.sub_string(0, end); }
    body.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").trim()
}

/// GET an API path and parse it, or () when every route failed.
fn api(path) {
    let url = API_URL + path;
    let body = "";
    try { body = http_get_with_headers(url, get_headers()); } catch { body = ""; }
    if !looks_like_json(body) {
        try { body = http_get_plain(url, get_headers()); } catch { body = ""; }
    }
    if !looks_like_json(body) && flaresolverr_is_available() {
        try { body = json_from_rendered(flaresolverr_get(url, 60000)); } catch { body = ""; }
    }
    if !looks_like_json(body) { return (); }
    let data = ();
    try { data = json_parse(body); } catch { data = (); }
    data
}

/// Pull the numeric gallery id out of an id, a "/g/{id}/" path, or a full URL.
fn extract_id(x) {
    let s = `${x}`;
    if s.contains("/g/") {
        let m = regex_find("/g/[0-9]+", s);
        return m.replace("/g/", "");
    }
    return regex_find("[0-9]+", s);
}

fn str_or(v, d) {
    if v == () { return d; }
    let s = `${v}`.trim();
    if s == "" { d } else { s }
}

fn thumb_url(path) {
    let p = str_or(path, "");
    if p == "" { return (); }
    if p.starts_with("http") { return p; }
    if p.starts_with("/") { p = p.sub_string(1); }
    `${THUMB_HOST}/${p}`
}

fn image_url(path) {
    let p = str_or(path, "");
    if p.starts_with("http") { return p; }
    if p.starts_with("/") { p = p.sub_string(1); }
    `${IMAGE_HOST}/${p}`
}

/// A listing entry (galleries / search / popular) -> SeriesInfo card.
fn parse_card(item) {
    if type_of(item) != "map" { return (); }
    let id = str_or(item["id"], "");
    if id == "" { return (); }
    let title = str_or(item["english_title"], str_or(item["japanese_title"], `Gallery ${id}`));
    let alt = [];
    let jp = str_or(item["japanese_title"], "");
    if jp != "" && jp != title { alt.push(jp); }
    #{
        id: id,
        title: title,
        alternate_titles: alt,
        cover_url: thumb_url(item["thumbnail"]),
        url: `${BASE_URL}/g/${id}/`,
        content_rating: "nsfw",
        status: "Completed",
        extra: #{ media_id: str_or(item["media_id"], ""), num_pages: item["num_pages"], source_name: "nhentai" }
    }
}

/// {result:[…], num_pages} (or a bare array) -> #{series, has_more}.
fn parse_listing(data, page) {
    let items = [];
    let last = 0;
    if type_of(data) == "array" {
        items = data;
    } else if type_of(data) == "map" && type_of(data["result"]) == "array" {
        items = data["result"];
        if data["num_pages"] != () { last = parse_int(`${data["num_pages"]}`); }
    }
    let series = [];
    for it in items {
        let s = parse_card(it);
        if s != () { series.push(s); }
    }
    let has_more = if last > 0 { page < last } else { false };
    #{ series: series, has_more: has_more && series.len() > 0 }
}

fn tags_of(g, kind) {
    let out = [];
    if type_of(g["tags"]) != "array" { return out; }
    for t in g["tags"] {
        if type_of(t) == "map" && str_or(t["type"], "") == kind {
            let n = str_or(t["name"], "");
            if n != "" { out.push(n); }
        }
    }
    out
}

fn join_array(arr, sep) {
    let result = "";
    let first = true;
    for item in arr {
        if first { result = `${item}`; first = false; }
        else { result = result + sep + `${item}`; }
    }
    result
}

/// Language code from the gallery's language tags ("translated" is not one).
fn language_code(langs) {
    for l in langs {
        if l == "english" { return "en"; }
        if l == "japanese" { return "ja"; }
        if l == "chinese" { return "zh"; }
        if l == "korean" { return "ko"; }
    }
    "en"
}

fn fetch_gallery(id_or_url) {
    let id = extract_id(id_or_url);
    if id == "" { throw `nhentai: invalid gallery id '${id_or_url}'`; }
    let g = api(`/galleries/${id}`);
    if type_of(g) != "map" || g["id"] == () { throw `nhentai: gallery ${id} not found or unreachable`; }
    g
}

fn upload_date(g) {
    let ts = g["upload_date"];
    if ts == () { return (); }
    ts
}

// ── Plugin interface ────────────────────────────────────────────────────────

fn get_source_info() {
    #{
        id: "nhentai-rhai",
        name: "nhentai",
        base_url: BASE_URL,
        version: "3.0.0",
        language: "en",
        supported_languages: ["en", "ja", "zh"],
        requires_authentication: false,
        capability_level: "http_only",
        nsfw: true,
        content_rating: "nsfw",
        content_types: ["doujinshi", "manga", "hentai"]
    }
}

fn search_series(query, page, auth) {
    let p = if page < 1 { 1 } else { page };
    let q = `${query}`.trim();
    // A bare gallery number or /g/ URL goes straight to that gallery.
    if regex_find("^[0-9]+$", q) != "" || q.contains("/g/") {
        try {
            let g = fetch_gallery(q);
            let s = parse_card(#{ id: g["id"], media_id: g["media_id"],
                english_title: g["title"]["english"], japanese_title: g["title"]["japanese"],
                thumbnail: g["thumbnail"]["path"], num_pages: g["num_pages"] });
            return #{ series: [s], has_more: false, total: 1 };
        } catch {}
    }
    if q == "" { return get_latest_updates(p, auth); }
    let data = api(`/search?query=${url_encode(q)}&sort=date&page=${p}`);
    let r = parse_listing(data, p);
    #{ series: r.series, has_more: r.has_more, total: r.series.len() }
}

fn get_latest_updates(page, auth) {
    let p = if page < 1 { 1 } else { page };
    parse_listing(api(`/galleries?page=${p}&per_page=25`), p)
}

fn get_popular(page, auth) {
    let p = if page < 1 { 1 } else { page };
    if p == 1 {
        let r = parse_listing(api("/galleries/popular"), 1);
        if r.series.len() > 0 { return r.series; }
    }
    // The popular endpoint has one page; past it use the all-time ranking.
    parse_listing(api(`/search?query=${url_encode("pages:>0")}&sort=popular&page=${p}`), p).series
}

fn browse(page, filters, auth) {
    get_latest_updates(page, auth)
}

// Catalog sync: newest galleries, 100 per page, capped (see catalog_max_pages).
fn get_catalog(page, auth) {
    let p = if page < 1 { 1 } else { page };
    let r = parse_listing(api(`/galleries?page=${p}&per_page=${catalog_page_size()}`), p);
    if p >= catalog_max_pages() { r.has_more = false; }
    r
}

fn get_series(id_or_url, auth) {
    let g = fetch_gallery(id_or_url);
    let id = `${g["id"]}`;
    let t = if type_of(g["title"]) == "map" { g["title"] } else { #{} };
    let title = str_or(t["english"], str_or(t["pretty"], str_or(t["japanese"], `Gallery ${id}`)));
    let alt = [];
    for x in [t["japanese"], t["pretty"]] {
        let s = str_or(x, "");
        if s != "" && s != title && !alt.contains(s) { alt.push(s); }
    }

    let artists = tags_of(g, "artist");
    let groups = tags_of(g, "group");
    let parodies = tags_of(g, "parody");
    let characters = tags_of(g, "character");
    let languages = tags_of(g, "language");
    let categories = tags_of(g, "category");

    let desc_parts = [];
    if parodies.len() > 0 { desc_parts.push("Parody: " + join_array(parodies, ", ")); }
    if characters.len() > 0 { desc_parts.push("Characters: " + join_array(characters, ", ")); }
    if groups.len() > 0 { desc_parts.push("Group: " + join_array(groups, ", ")); }
    if languages.len() > 0 { desc_parts.push("Language: " + join_array(languages, ", ")); }

    let cover = if type_of(g["cover"]) == "map" { thumb_url(g["cover"]["path"]) } else { () };
    if cover == () && type_of(g["thumbnail"]) == "map" { cover = thumb_url(g["thumbnail"]["path"]); }

    #{
        id: id,
        title: title,
        alternate_titles: alt,
        description: join_array(desc_parts, "\n"),
        cover_url: cover,
        authors: artists,
        artists: artists,
        status: "Completed",
        genres: categories,
        tags: tags_of(g, "tag"),
        year: (),
        content_rating: "nsfw",
        url: `${BASE_URL}/g/${id}/`,
        extra: #{
            media_id: str_or(g["media_id"], ""),
            num_pages: g["num_pages"],
            parodies: parodies,
            characters: characters,
            groups: groups,
            languages: languages,
            source_site: "nhentai",
            source_name: "nhentai",
            auto_match_metadata: true
        }
    }
}

/// nhentai galleries are single-chapter works.
fn get_chapters(series_id, auth) {
    let g = fetch_gallery(series_id);
    let id = `${g["id"]}`;
    let t = if type_of(g["title"]) == "map" { g["title"] } else { #{} };
    let ch = #{
        id: id,
        series_id: id,
        number: "1",
        title: str_or(t["pretty"], str_or(t["english"], "")),
        volume: (),
        language: language_code(tags_of(g, "language")),
        scanlator: str_or(g["scanlator"], ""),
        url: `${BASE_URL}/g/${id}/`,
        page_count: g["num_pages"],
        extra: #{ is_oneshot: true }
    };
    let ts = upload_date(g);
    if ts != () { ch.published_at = ts; }
    [ch]
}

fn get_chapter_pages(chapter_id, auth) {
    let g = fetch_gallery(chapter_id);
    let referer = `${BASE_URL}/g/${g["id"]}/`;
    let pages = [];
    if type_of(g["pages"]) != "array" { return pages; }
    let i = 0;
    for pg in g["pages"] {
        let path = str_or(pg["path"], "");
        if path == "" { continue; }
        pages.push(#{
            index: i,
            url: image_url(path),
            headers: #{ "Referer": referer },
            referer: referer
        });
        i += 1;
    }
    pages
}

fn get_popular_tags() {
    [
        "english", "japanese", "chinese", "translated",
        "full color", "sole female", "sole male", "manga", "doujinshi"
    ]
}
