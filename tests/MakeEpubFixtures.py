"""Create small, independent, DRM-free EPUB fixtures with the standard ZIP writer."""
import base64
import pathlib
import sys
import zipfile

ROOT = pathlib.Path(sys.argv[1])
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jF6sAAAAASUVORK5CYII=")
(ROOT / "cover.png").write_bytes(PNG)
container = """<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="Volumes/Leaf/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""
xml_head = '<?xml version="1.0" encoding="UTF-8"?>'
dc = "http://purl.org/dc/elements/1.1/"
opf = "http://www.idpf.org/2007/opf"
xhtml = "http://www.w3.org/1999/xhtml"

def xdoc(title, text):
    return f'{xml_head}<html xmlns="{xhtml}"><head><title>{title}</title></head><body><h1>{title}</h1><p>{text}</p></body></html>'

def archive(name, members):
    with zipfile.ZipFile(ROOT / name, "w") as z:
        z.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        for path, value in members.items():
            z.writestr(path, value, compress_type=zipfile.ZIP_DEFLATED)

def book(edition):
    v3 = edition == 3
    title = "Field Notes " + str(edition)
    base = "Volumes/Leaf/"
    ncx = f'{xml_head}<ncx:ncx xmlns:ncx="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><ncx:head><ncx:meta name="dtb:uid" content="local-fixture-2"/></ncx:head><ncx:docTitle><ncx:text>{title}</ncx:text></ncx:docTitle><ncx:navMap>'
    for i, (label, ref) in enumerate([("First stop","Caf%C3%A9%20One.xhtml#start"),("Last stop","Two.xhtml")], 1):
        ncx += f'<ncx:navPoint id="n{i}" playOrder="{i}"><ncx:navLabel><ncx:text>{label}</ncx:text></ncx:navLabel><ncx:content src="../Text/{ref}"/></ncx:navPoint>'
    ncx += '</ncx:navMap></ncx:ncx>'
    nav = f"""{xml_head}<html xmlns="{xhtml}" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body>
      <nav epub:type="toc"><h1>Contents</h1><ol><li><a href="../Text/Caf%C3%A9%20One.xhtml#start">First stop</a></li>
      <li><a href="../Text/Two.xhtml">Last stop</a></li></ol></nav></body></html>"""
    nav_item = '<opf:item id="toc" href="Nav/index.xhtml" media-type="application/xhtml+xml" properties="nav"/>' if v3 else '<opf:item id="toc" href="Nav/index.ncx" media-type="application/x-dtbncx+xml"/>'
    cover_attr = ' properties="cover-image"' if v3 else ''
    toc_attr = '' if v3 else ' toc="toc"'
    props = '<opf:meta property="dcterms:modified">2020-01-01T00:00:00Z</opf:meta>' if v3 else '<opf:meta name="cover" content="art"/>'
    package = f"""{xml_head}<opf:package xmlns:opf="{opf}" xmlns:dc="{dc}" version="{ '3.0' if v3 else '2.0' }" unique-identifier="uid">
      <opf:metadata><dc:identifier id="uid">local-fixture-{edition}</dc:identifier><dc:language>en</dc:language><dc:title>{title}</dc:title><dc:creator>F. Author</dc:creator>{props}</opf:metadata>
      <opf:manifest><opf:item id="last" href="Text/Two.xhtml" media-type="application/xhtml+xml"/>{nav_item}
      <opf:item id="art" href="Art/blue%20tile.png" media-type="image/png"{cover_attr}/>
      <opf:item id="first" href="Text/Caf%C3%A9%20One.xhtml" media-type="application/xhtml+xml"/></opf:manifest>
      <opf:spine{toc_attr}><opf:itemref idref="first"/><opf:itemref idref="last"/></opf:spine></opf:package>"""
    archive("fixture" + str(edition) + ".epub", {
        "META-INF/container.xml": container,
        base + "book.opf": package,
        base + ("Nav/index.xhtml" if v3 else "Nav/index.ncx"): nav if v3 else ncx,
        base + "Art/blue tile.png": PNG,
        base + "Text/Two.xhtml": xdoc("Second interior title", "chapter-last-" + str(edition)),
        base + "Text/Café One.xhtml": xdoc("First interior title", "chapter-first-" + str(edition)),
    })

book(2)
book(3)
# Some Files providers vend an expanded EPUB package. Build one from our own
# synthetic members; UTF-16 XHTML references assets using normal relative URLs.
with zipfile.ZipFile(ROOT / "fixture3.epub") as bookzip:
    package = ROOT / "provider.epub"
    for item in bookzip.namelist():
        data = bookzip.read(item)
        if item.endswith("book.opf"):
            data = data.replace(b"Field Notes 3", b"Files Package")
            data = data.replace(b"</opf:manifest>", b'<opf:item id="css" href="Styles/reader.css" media-type="text/css"/></opf:manifest>')
        elif item.endswith("Café One.xhtml"):
            html = data.decode("utf-8").replace("UTF-8", "UTF-16")
            html = html.replace("</head>", '<link rel="stylesheet" href="../Styles/reader.css"/></head>')
            html = html.replace("</body>", '<a href="Two.xhtml#last">Continue</a><img alt="" src="../Art/blue%20tile.png"/></body>')
            data = html.encode("utf-16")
        target = package / item
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
    stylesheet = package / "Volumes/Leaf/Styles/reader.css"
    stylesheet.parent.mkdir(parents=True, exist_ok=True)
    stylesheet.write_bytes(b"body { line-height: 1.45; }\n")
# Plain incomplete file a library user might pick accidentally: should leave no stored book or orphaned files.
archive("incomplete.epub", {"META-INF/container.xml": container})
