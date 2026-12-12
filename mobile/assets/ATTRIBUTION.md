Natural Earth 1:110m Admin 0 Countries, public domain. Source: https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_110m_admin_0_countries.geojson
Downloaded 2026-09-18. Overview only; no navigation data.


`poland_warning_boundaries.geojson` — Państwowy Rejestr Granic (GUGiK),
[wydanie z sierpnia 2025 w WGS84](https://github.com/waszkiewiczja/GeoJSON-Polska-Wojewodztwa-Powiaty-Gminy/blob/main/powiaty.json).
Wspólne granice uproszczono z tolerancją 180 m. Z powiatów połączonych
według TERYT powstały województwa i obrys Polski. Dane do mapy przeglądowej.

`poland_terc.json` — Główny Urząd Statystyczny, rejestr TERYT, zbiór TERC w wersji
podstawowej. [Eksport TERC z 17 lipca 2026 r.](https://github.com/KGPSP/SGR-ANALIZA/tree/main/materialy_referencyjne/teryt-referencyjny-2026-07-17/csv)
zawiera jednostki według stanu na 1 stycznia 2026 r. Aby odświeżyć słownik,
pobierz pełny plik CSV TERC z [eTERYT](https://eteryt.stat.gov.pl/eTeryt/rejestr_teryt/udostepnianie_danych/baza_teryt/uzytkownicy_indywidualni/pobieranie/pliki_pelne.aspx)
i uruchom `python3 scripts/import-terc.py ścieżka/do/TERC.csv`.
