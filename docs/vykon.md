# Měření načítání fotografií

Lokální MacBookPro18,1, arm64, macOS 26.7.5, SSD, hlavní displej 3440 × 1440 bodů při 2×. Příkaz `make benchmark` sestaví optimalizovaný program se stejnou implementací výpisu a dekódování, jakou používá aplikace. Test generuje JPEGy 1920 × 1280, 234 259 až 454 515 bajtů na soubor, celkem zhruba 33, 332 a 3 318 MiB. Za viditelnou oblast počítá 30 náhledů s delší stranou do 512 px.

Pro každou velikost proběhlo pět dvojic měření. První běh vždy začíná v novém procesu. Druhý se do stejné složky vrací po návštěvě sousední složky. Systémová cache zůstává pod správou macOS. Časy zahrnují načtení jmen, řazení a dodání obrázků, nikoli výpočet rozložení SwiftUI nebo překreslení okna. RSS patří procesu testu. Výsledky nelze bez dalšího vztáhnout na RAW, síťové disky nebo knihovny s řádově většími zdroji.

## Výchozí měření s cache dekódovaných obrázků

Dvojice časů udávají medián a maximum v milisekundách.

| JPEGů | První miniatura | 30 miniatur | První po návratu | 30 po návratu | Max. RSS |
|---:|---:|---:|---:|---:|---:|
| 100 | 22,45 / 23,06 | 96,27 / 124,03 | 4,15 / 4,67 | 4,27 / 4,68 | 52,38 MiB |
| 1 000 | 59,04 / 71,24 | 133,21 / 149,62 | 37,73 / 39,56 | 38,35 / 39,91 | 62,31 MiB |
| 10 000 | 367,44 / 395,98 | 445,75 / 470,90 | 346,72 / 376,25 | 347,36 / 376,41 | 145,20 MiB |

Při návratu do největší složky trvalo dodání zbývajících 29 obrázků méně než milisekundu po prvním. Z toho vychází priorita omezit opakovaný výpis a řazení. Cílem na tomto stroji je medián do 500 ms pro první sadu 30 při prvním načtení a do 50 ms po návratu do nezměněné složky.

## Po přidání cache výpisů

| JPEGů | První miniatura | 30 miniatur | První po návratu | 30 po návratu | Max. RSS |
|---:|---:|---:|---:|---:|---:|
| 100 | 19,26 / 20,77 | 87,83 / 92,78 | 0,26 / 0,31 | 0,64 / 0,74 | 52,77 MiB |
| 1 000 | 54,12 / 55,86 | 123,43 / 123,83 | 0,26 / 0,37 | 0,68 / 0,76 | 62,34 MiB |
| 10 000 | 349,96 / 354,10 | 420,97 / 427,47 | 0,30 / 0,35 | 0,72 / 0,76 | 145,09 MiB |

Cache obsahuje nejvýše osm výpisů a 32 000 položek. Při návratu ověřuje místní svazek, přístup k adresáři, identitu a časy změny. Explicitní Refresh (⌘R) výpis načte znovu. Při neúspěšné kontrole se uložený obsah nepoužije. Miniatury mají samostatnou paměťovou cache s cílovým limitem 96 MiB. Návrat po ukončení procesu nebo vyřazení z cache vyžaduje nové načtení.

## Závěrečné měření 0.4.0

Stejný stroj, stejné rozměry a počty JPEGů a pět párů na každou velikost. Běh začal po dokončení kompilace a testů. Dvojice jsou medián / maximum, časy v ms. Sloupec RSS uvádí špičku za celou dvojici.

| JPEGů | První miniatura | 30 miniatur | První po návratu | 30 po návratu | RSS v MiB |
|---:|---:|---:|---:|---:|---:|
| 100 | 16,31 / 16,98 | 82,49 / 84,76 | 0,16 / 0,35 | 0,41 / 0,60 | 52,25 / 53,83 |
| 1 000 | 49,59 / 49,91 | 115,57 / 116,91 | 0,16 / 0,18 | 0,47 / 0,52 | 62,17 / 62,42 |
| 10 000 | 330,28 / 343,61 | 397,59 / 409,73 | 0,16 / 0,19 | 0,50 / 0,59 | 145,16 / 145,56 |

Oba cíle datové vrstvy prošly. V této zkoušce se všech 30 požadovaných miniatur při návratu vešlo do paměťové cache. Měření nepokrývá navigaci oknem, načítání SQLite hodnocení, SwiftUI, posouvání ani render celé aplikace.
