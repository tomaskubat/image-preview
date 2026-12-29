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

## Snímky obrazovky a návrat ve složce

Stejný stroj, 28. 12. 2026. Fixture tvoří 280 PNG s průhledností o rozměru 2400 × 1950 px, 151 až 153 kB na soubor. U PNG stojí každý náhled plné dekódování zdroje, takže menší cílová velikost dekódování nezrychlí. Test naplní první výřez 56 dlaždic, projde celou složku po výřezech a vrátí se na první výřez. Tři běhy, časy v ms, uvedený je medián. Původní kód je revize `00e5e16`.

| Kód | Náhled | První výřez | Celá složka | Návrat na první výřez |
|---|---:|---:|---:|---:|
| Původní | 512 px | 522,6 | 2 577,1 | 516,5 |
| Nový | 512 px | 286,6 | 1 408,7 | 0,8 |
| Nový | 320 px | 285,5 | 1 386,1 | 0,8 |

Původní kód dekódoval tři náhledy současně a všechny dekódované obrázky sdílely jednu cache s limitem 96 MiB. Náhled 512 px tohoto snímku má 852 kB, takže se jich vešlo asi 118 z 280 a návrat nahoru dekódoval celý výřez znovu. Dlaždice navíc při odrolování svůj obrázek zahodila a hotový náhled čekal ve frontě za rozpracovanými dekódováními.

Nový kód má pro náhledy vlastní cache s limitem podle paměti stroje (192 až 768 MiB) a obrázek z paměti vrací synchronně při stavbě dlaždice. Dekóduje nejvýše šest náhledů současně, požadavky na stejný soubor sdílejí jedno dekódování a započaté dekódování se dokončí a uloží, i když dlaždice mezitím zmizela. Mřížka žádá náhled 320 nebo 512 px podle velikosti dlaždice a přednačítá řady jednu obrazovku nad a dvě pod výřezem. Na skutečné složce 276 snímků obrazovky (medián 2,8 MP, největší 24,9 MP) trvá jedno dekódování typicky 17 ms a nejvýše 253 ms.

Měření pokrývá datovou vrstvu. První zobrazení složky po spuštění aplikace stále platí plné dekódování, protože náhledy se neukládají na disk. Scénář je součástí `make benchmark`.

## Překreslování při změně výběru

Měřeno počtem vyhodnocení `body` při pěti změnách výběru (klik a čtyři šipky) ve složce Mountains s 22 fotkami, okno 1120 × 740.

| Pohled | Dřív | Teď |
|---|---:|---:|
| Okno (`BrowserWindow`) | 9 | 0 |
| Strom složek | 9 | 0 |
| Řádky stromu | 153 | 0 |
| Dlaždice mřížky | 198 | 110 |
| Rolovací mřížka | součást okna | 8 |

Okno už nečte výběr, hodnocení ani požadavek na pozici rolování. Čtou je jen pohledy, které je zobrazují: mřížka, náhled v postranním panelu, stavový řádek a tlačítka nástrojové lišty. Dlaždice se při změně výběru vyhodnotí všechny, které jsou na obrazovce, protože každá čte celou množinu výběru. Je to levné, obrázek dlaždice se při tom nenačítá znovu.

Prohlížeč při přechodu na další fotku nakreslí snímek, který už je v paměti. Když v paměti není, nechá při velikosti podle okna nejdéle 200 ms předchozí fotku a teprve potom ukáže indikátor načítání. Hodnocení se čte před zobrazením fotek, nejdéle 100 ms, a při návratu do navštívené složky se ukáže z paměti hned.


## Review po přidání hledání, hodnocení v souborech a hromadných příkazů

Review nových funkcí měřilo na složce s 20 000 soubory, z toho 10 % hodnocených, s teplou cache souborů. Měřicí skripty byly jednorázové a v repozitáři nejsou.

| Co se dělo | Před opravou | Po opravě |
|---|---|---|
| Změna jedné hvězdičky | Aplikace znovu přečetla atributy celé složky, 337 ms, a po události ze sledování složky ještě jednou. | Zobrazí se rovnou zapsaná hodnota. Po události se čtou jen soubory, které událost jmenuje. |
| Hromadné přejmenování nebo přesun | Zapamatovaný výběr se přestavěl pro každý soubor zvlášť. Pro 5 000 fotek to vychází asi na 18 s hlavního vlákna. | Výběr se přemapuje jednou na konci příkazu a sledování složky se během příkazu odkládá. |
| Změna v podsložce při zobrazeném hledání | Index názvů se zahodil, mřížka se vyprázdnila a hledání začalo znovu. V domovské složce chodí taková událost zhruba každé 2 s. | Výsledky zůstanou na obrazovce. Nový index se přečte na pozadí, nejvýš jeden najednou, a vymění se až celý. Index zneplatní jen změna složky nebo obrázku. |
| Hodnocení u výsledků hledání | Pro každou složku výsledků se četly atributy všech jejích souborů a hledání na to čekalo. Cesty 10 000 výsledků se počítaly na hlavním vlákně, 117 ms. | Hodnocení se čte stranou jen pro nalezené soubory a hledání na ně nečeká. |
| Dlouhé kopírování do otevřené složky | Každá událost zrušila rozběhnuté čtení výpisu, takže se při trvalém přísunu souborů nedokončilo žádné. | Rozběhnuté čtení doběhne a naplánuje se nejvýš jedno další. |
| Kontextová nabídka nad velkým výběrem | Pravidlo pro ukázky se počítalo pro každou fotku znovu, 146 ms pro 10 000 fotek a dvakrát za nabídku. Open With se plnilo při každém kliknutí. | Cesta k ukázkám se spočítá jednou, pravidlo se ptá jednou za nabídku a Open With se plní až při otevření podnabídky. |

`make benchmark` po těchto úpravách neukázal změnu v načítání náhledů. Neopraveno zůstává: druhé okno nad stejnou složkou se při hromadném příkazu obnovuje po každém souboru, Koš neukazuje průběh a první čtení hodnocení velké složky dál trvá stovky milisekund, protože se čte atribut každého souboru.

## Fotky jen v iCloudu a návrat z prohlížeče

Složka na Ploše synchronizované s iCloud Drive měla 860 souborů a 452 z nich nebylo stažených. Takový soubor má na disku jen záznam a každé čtení jeho obsahu ho nejdřív stáhne. Aplikace obsah četla kvůli náhledu, kvůli datu pořízení při řazení a kvůli řádku s rozměry v panelu Preview.

| Co se dělo | Před opravou | Po opravě |
|---|---|---|
| Řazení 12 nestažených JPEG podle Date Taken | 2,05 s a všech 12 souborů se stáhlo. Hledání přes podsložky tak čekalo na stažení všech nalezených fotek. | 1,6 ms, nic se nestáhne. Nestažená fotka se řadí podle data vytvoření souboru. |
| Náhledy 12 nestažených JPEG | Každý náhled stáhl celý soubor a držel jedno z dekódovacích vláken. | 0,95 s napoprvé a 45 ms podruhé, nic se nestáhne. Obrázek dodá QuickLook z iCloud Drive. |
| Náhledy 280 PNG z `make benchmark` | 1372 ms na celou složku se 6 dekódovacími vlákny. | 1040 ms s 8 vlákny. |
| Zavření prohlížeče zpět do mřížky, složka s 2 500 fotkami | Hlavní vlákno stálo asi 340 ms. Strom složek, panel Preview i mřížka se stavěly znovu. | Asi 250 ms. Prohlížeč se kreslí nad mřížkou, která zůstává na místě. |

Stažené snímky obrazovky se dekódují rychle: 120 PNG z té složky, v průměru 3,7 Mpx, trvá 539 ms na 6 vláknech a 463 ms na 8. Dvoustupňové kreslení by u nich nic neušetřilo, protože PNG nemá vložený náhled a ImageIO ho musí dekódovat celý.

Ze zbylých 250 ms při zavření prohlížeče připadá zhruba třetina na panel nástrojů. SwiftUI ho při každé změně položek sestaví znovu a skrytí položek místo jejich odebrání vyšlo stejně draho. Zbavit se toho znamená kreslit ovládání prohlížeče mimo panel nástrojů, což mění vzhled a není hotové.

