.pragma library

// Tabela extensão -> tipo, espelho de FileKind::from_extension (src/core/entry.rs).
// Um teste em entry.rs confere que as duas continuam iguais.
var IMAGE = ["jpg", "jpeg", "png", "gif", "webp", "bmp", "svg", "heic", "heif", "avif", "ico", "tif", "tiff", "jxl", "psd", "xcf", "raw", "cr2", "nef", "arw", "dng"];
var AUDIO = ["mp3", "flac", "ogg", "oga", "opus", "wav", "m4a", "aac", "wma", "aif", "aiff", "mid", "midi", "ape", "wv"];
var VIDEO = ["mp4", "mkv", "avi", "mov", "webm", "m4v", "3gp", "wmv", "flv", "mpg", "mpeg", "ogv", "mts", "m2ts", "vob"];
var CODE = ["rs", "qml", "js", "mjs", "cjs", "ts", "tsx", "jsx", "py", "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "sh", "bash", "zsh", "fish", "json", "jsonc", "toml", "yaml", "yml", "html", "htm", "css", "scss", "sass", "less", "java", "kt", "kts", "go", "rb", "php", "sql", "xml", "lua", "cs", "swift", "dart", "vue", "svelte", "ini", "conf", "cfg", "gradle", "cmake", "mk", "nix", "pl", "r", "hs", "ex", "exs", "zig", "asm", "ipynb"];
var ARCHIVE = ["zip", "tar", "gz", "tgz", "xz", "txz", "bz2", "tbz2", "7z", "rar", "zst", "lz4", "lzma", "cab", "iso", "deb", "rpm", "apk", "jar", "figcraft"];
var DOC = ["pdf", "md", "txt", "doc", "docx", "odt", "rtf", "xls", "xlsx", "ods", "csv", "tsv", "ppt", "pptx", "odp", "epub", "mobi", "djvu", "log", "tex"];

function ext(name) {
    var i = name.lastIndexOf(".");
    return i > 0 ? name.substring(i + 1).toLowerCase() : "";
}

// "image" | "audio" | "video" | "code" | "archive" | "doc" | "other"
function kindOf(name) {
    var e = ext(name);
    if (e === "") return "other";
    if (IMAGE.indexOf(e) !== -1) return "image";
    if (AUDIO.indexOf(e) !== -1) return "audio";
    if (VIDEO.indexOf(e) !== -1) return "video";
    if (CODE.indexOf(e) !== -1) return "code";
    if (ARCHIVE.indexOf(e) !== -1) return "archive";
    if (DOC.indexOf(e) !== -1) return "doc";
    return "other";
}
