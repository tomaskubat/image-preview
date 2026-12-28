# Image Preview • specifikace a výchozí návrh

V aktuální verzi se systémový disk a větev Users rozbalí automaticky. Otevření přes ⌘O zůstává volitelnou zkratkou. Prohlížeč vypisuje jednotlivé složky. Rekurzivní procházení fotek všech podsložek zůstává návrhem.

Cílem je rychle projít složku na disku, otevřít fotku a vrátit se k rozdělanému výběru v jediném okně. Měřítkem jsou scénáře níže.

## Image Preview 0.5 • Finder

Aplikace má v systému název Image Preview a vlastní ikonu. Pro podporované formáty se nabízí jako alternativní prohlížeč přes Open With. Výchozí asociace uživatele zůstávají beze změny. Aplikace zpracuje soubory předané macOS při startu i během práce. Hromadný výběr otevře jako jednu sérii, včetně obrázků z různých složek. Esc vrátí uživatele k procházení složky. Nový požadavek nesmí zahodit úpravy rozpracované v editoru.

## Jazyk

Vlastní rozhraní aplikace je anglicky, včetně menu, nápovědy, přístupnostních popisků a chyb. Uživatelská jména souborů a adresářů ponechat v původním znění. Systémové dialogy se mohou řídit nastavením macOS.

## Rozložení okna

| ID | Akce | Očekávaný výsledek |
|---|---|---|
| A1 | Otevřít okno ve světlém i tmavém režimu | Vlevo strom a pod ním náhled. Vpravo cesta, mřížka a stav výběru. Systémové písmo, barvy a aktivní výběr. Hlavní plocha zůstává volná pro fotky. |
| A2 | Táhnout svislou hranou, také mimo její původní polohu | Celý levý panel mění šířku, mřížka přepočítá počet sloupců. Aktivní fotka a výběr se nezmění. |
| A3 | Táhnout vodorovnou hranou nad náhledem nahoru a dolů | Mění se prostor pro náhled proti stromu, nikoli šířka panelu. Obraz drží poměr stran a je celý vidět. |
| A4 | Zkusit krajní polohy a změnu velikosti okna | Strom i mřížka zůstávají použitelné, žádný ovladač nepřekryje obsah. Dvojklik obnoví příslušný výchozí rozměr. Ověřit při 1024 × 700 a 1440 × 900. |
| A5 | Přepnout složku a vrátit se, otevřít detail a stisknout Esc | Rozměry panelů se zachovají, i po opětovném spuštění. |

## Chování nativní aplikace

1. **Browser.** Otevření adresáře nevytváří import ani kopie originálů. Výchozí seznam obsahuje jen soubory dané složky. Procházení včetně podsložek bude samostatná volba. Strom načítá děti až při rozbalení. Cesta složky, počet fotek a posuvník velikosti náhledů sdílejí jeden řádek pod mřížkou. Kliknutí vybere soubor a načte náhled. ⌘ přepíná jednotlivé položky, Shift vybírá rozsah. Řadit lze podle názvu, data pořízení, data změny, velikosti a typu, vzestupně i sestupně. Fotka bez data pořízení se řadí podle vzniku souboru. Změna řazení drží výběr podle identity souboru. Historie uchovává složku, výběr a první viditelný soubor s posunem. Nedostupný disk, prázdná složka, chybějící oprávnění a nečitelná fotka mají odlišné stavy. Aplikace sleduje otevřenou složku a změny provedené jinde promítne do mřížky sama, se zachováním výběru. Soubory v podsložkách mřížku nemění. Hledání podle názvu prochází otevřenou složku včetně podsložek. Názvy se načtou jednou na pozadí do paměti a dotaz se vyhodnocuje při psaní, výsledky přibývají už během načítání. Na velikosti písmen a diakritice nezáleží. Po spuštění se otevře složka, ve které byla aplikace zavřena. Když mezitím zanikla, otevře se nejbližší existující nadřazená složka. Dvojklik na složku ve stromu ji rozbalí nebo sbalí stejně jako šipka. Kontextová nabídka složky ve stromu ji přidá mezi oblíbené. Oblíbené složky se vypisují nad stromem, pamatují se mezi spuštěními a jejich kontextová nabídka je zase odebere. Panel náhledu ukazuje název souboru, formát a rozměry po uplatnění orientace a pravým tlačítkem nabízí stejnou nabídku jako náhled v mřížce. Velikost náhledů se pamatuje mezi spuštěními. Zavření posledního okna aplikaci ukončí. Náhled lze přetáhnout do jiné aplikace, která dostane kopii a originál zůstane na místě.
2. **Viewer.** Dvojklik, Enter nebo mezerník přepne do detailu. Při jednom výběru sérii tvoří viditelný seřazený seznam, při více výběrech jen vybrané položky ve stejném pořadí. Začíná se aktivní fotkou. Šipky končí na hranici série. Zobrazit pozici, jméno, přizpůsobení oknu, 100 % a posuv. Celou obrazovku ovládá zelené tlačítko okna. Mezerník vrátí z detailu k náhledům, takže stejná klávesa přepíná oba pohledy. Esc nejdřív ukončí celou obrazovku, pak detail. Po návratu ukázat poslední snímek a zachovat vícenásobný výběr. Zmizelý soubor nesmí zaměnit zbývající snímky.
3. **Organizace.** Nejdřív hodnocení 0–5, filtr a EXIF pouze pro čtení. Hodnocení se ukládá do rozšířeného atributu souboru `com.apple.metadata:kMDItemStarRating`, takže obsah fotky zůstává beze změny a hodnocení jde se souborem při přesunu i kopii mimo aplikaci. Kde disk atributy neumí, a u ukázek, zůstává hodnocení v lokální databázi. Testovací režim na soubory nezapisuje. Přejmenování a přesouvání přidat samostatně s obsluhou kolizí a chyb. Přetažení náhledu na složku ve stromu nebo v oblíbených vyžádá stejný přesun včetně potvrzení. Při testech zapisovat jen do dočasných kopií.
4. **Editor.** Otočení, ořez, expozice, kontrast a sytost. Náhled před a po, vrácení změn, export do nové kopie. Zrušení ponechá originál beze změny.
5. **Převody.** Kontextová nabídka náhledu nabízí Resize, Export a Duplicate. Resize má předvolby Small, Medium a Large podle delší strany (1024, 2048 a 3840 px) a vlastní rozměr, zachovává poměr stran a fotku nezvětšuje. Výsledek uloží jako novou fotku, nebo po potvrzení nahradí originál. Původní soubor se při tom přesune do Koše a hodnocení fotky zůstane. Export zapíše kopii jako JPEG, PNG, HEIC nebo TIFF s volbou kvality a metadat. Duplicate vytvoří ve stejné složce kopii `Název copy` včetně hodnocení a vybere ji. Move to Trash a klávesa Delete v mřížce přesunou vybrané fotky do Koše, vždy až po potvrzení, a výběr přejde na následující fotku. Nový soubor nikdy nepřepíše existující. Resize, Export, Duplicate, Rename, Move To a Move to Trash platí pro celý výběr, když je fotka pod kurzorem jeho součástí. Hromadné přejmenování dává společný název a pořadové číslo. Běh ukazuje průběh, jde zastavit a fotku, kterou nejde zpracovat, přeskočí a ohlásí. Každý z těchto příkazů jde vrátit přes Edit > Undo a zopakovat přes Redo. Undo vrací soubory z Koše na původní místo a soubory, které příkaz vytvořil, do Koše přesouvá.

## Technický návrh k ověření

- Cílová platforma je macOS 26+ a Apple Silicon. Aplikace se distribuuje přes vydání na GitHubu, je podepsaná vlastním certifikátem a aktualizuje se přes Sparkle. Sandbox zůstává otevřený.
- SwiftUI pro scénu, menu, příkazy a nastavení. Pro dělení okna prověřit vnořené [NSSplitViewController](https://developer.apple.com/documentation/appkit/nssplitviewcontroller), pro strom NSOutlineView a pro mřížku [NSCollectionView](https://developer.apple.com/documentation/appkit/nscollectionview). Začít s malým měřitelným průchodem. Jeden vlastník výběru na okno, žádná soupeřící kopie stavu v AppKit.
- Stav okna nese aktuální složku, generaci načítání, seřazené identifikátory, výběr, aktivní položku, kotvu rozsahu a historii. Detail dostane neměnnou sekvenci ID a pozici. Změna složky ruší staré požadavky. Dokončený výsledek lze použít jen pro odpovídající generaci a soubor.
- Výpis a dekódování mimo hlavní vlákno. Miniatury přes [ImageIO](https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex(_:_:_:)) s orientací a cílovým počtem pixelů. Viditelné buňky mají přednost, počet souběžných úloh i paměť jsou omezené. Klíč cache zahrnuje identitu, verzi souboru a velikost náhledu. Diskovou cache doplnit podle měření. Přístup k editoru nesmí podmiňovat zobrazení mřížky.
- Testovat JPEG, PNG, HEIC, TIFF, orientované snímky, průhlednost, panoramata, velké a poškozené soubory. Rozsah RAW stanovit až podle vzorků.
