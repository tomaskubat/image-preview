# Ověření nativní aplikace Image Preview

## Příprava

1. Z kořene repozitáře spusť `make build`. Ověř, že `.build/local/Build/Products/Release/Image Preview.app` má identifikátor `local.image-preview`.
2. Připrav kopii ukázkových složek pro systémový dialog otevření. Vytvoř dočasný adresář příkazem `SAMPLE_TEST_ROOT=$(mktemp -d /tmp/image-preview-e2e.XXXXXX)` a spusť `rsync -a --exclude "*.md" Samples/ "$SAMPLE_TEST_ROOT/Samples/"`. Pro P1-07 přidej prázdnou složku a do jiné složky prázdný soubor `DSC_broken.jpg`.
3. Otevři `.build/local/Build/Products/Release/Image Preview.app` a pracuj s jejím skutečným oknem. Pro kontrolu obrazu a jmen používej vestavěné ukázky nebo dočasnou kopii. Před a po testu zkontroluj shodu kontrolních součtů použitých souborů.

## Scénáře P1

| ID | Postup | Očekávaný výsledek |
|---|---|---|
| P1-01 | Otevři aplikaci. Pokud se ukázky nenačtou samy, otevři dočasnou složku `Samples` přes ovládání pro volbu složky. Rozbal ji ve stromu a zvol `Mountains`. Vyber `DSC_4218.jpg`. | Strom je vlevo nad náhledem a mřížka vpravo obsahuje 22 fotek. Cesta ukazuje `Mountains`, výběr zvýrazní správnou položku a náhled zobrazí správnou fotku a její název. Popisky aplikace jsou anglicky. |
| P1-02 | V `Mountains` táhni svislou hranu vlevo, vpravo a mimo její původní polohu. Potom táhni vodorovnou hranu nad náhledem nahoru a dolů. | Svislá hrana mění šířku celého levého panelu a mřížka přepočítá počet sloupců. Vodorovná hrana mění výšku náhledu proti stromu. Náhled drží poměr stran a stále ukazuje stejnou fotku. |
| P1-03 | Dotáhni obě hrany k oběma krajům a dvakrát klikni na každou zvlášť. Opakuj ve velkém a zmenšeném okně, ideálně při 1440 × 900 a 1024 × 700 bodech. | Strom i mřížka jsou v krajních polohách dostupné a ovladače se nepřekrývají. Dvojklik obnoví příslušný výchozí rozměr. |
| P1-04 | Změň oba rozměry. Přepni `Mountains` → `New York` → `Mountains`. Dvojklikem otevři vybraný snímek a stiskni Esc. | `New York` obsahuje 7 fotek, po návratu ukazuje `Mountains` opět 22. Rozměry panelů se zachovají při přepnutí složky i při návratu z detailu. |
| P1-05 | V `Mountains` otevři dvojklikem `DSC_4218.jpg` a přejdi šipkou vpravo na další fotografii. Ukonči detail Esc. | Detail začne na `DSC_4218.jpg`, šipka ukáže `DSC_4219.jpg` a po návratu ji mřížka zobrazí jako aktivní. |
| P1-06 | Otevři přes systémový dialog dočasnou složku `Coast`. Vyber fotku, otevři detail a vrať se Esc. | Strom, cesta a mřížka odrážejí zvolenou složku a viditelné jsou pouze její tři ukázkové snímky. Náhled a detail se vykreslí. |
| P1-07 | Otevři prázdnou dočasnou složku. Poté otevři dočasnou složku s poškozeným JPEGem a zkus jej vybrat a otevřít. | Prázdná složka má srozumitelný stav bez fotek. Poškozený obrázek aplikaci nezavře a ukáže srozumitelný stav místo fotografie. |
| P1-08 | Ověř okno ve světlém i tmavém vzhledu, pokud je daný vzhled dostupný na testovacím stroji. | Text, zvýraznění výběru a dělicí hrany jsou čitelné a obsah zůstane na svém místě. |

Zapiš datum, testovanou revizi, verzi macOS, velikost okna a u každého scénáře výsledek `PASS`, `FAIL` nebo `BLOCKED`. U nálezu připiš konkrétní kroky, pozorovaný výsledek a případně snímek okna.

## Regrese

Pro lokální kontrolu spusť `make test`, `make build` a `open -n ".build/local/Build/Products/Release/Image Preview.app" --args -ImagePreviewTestMode YES`. Zkontroluj, zda je aktivní správné testovací okno. Tento režim neobnovuje osobní složku a hodnocení drží v paměti. Přežití restartu se ověřuje samostatným testem s dočasnou SQLite databází. Testovací režim nijak nebrání skutečným operacím na disku. **Všechny operace se soubory prováděj pouze v izolované dočasné složce.**

| Oblast | Scénář | Kontrola |
|---|---|---|
| Strom | Spustit bez přidávání složek, rozbalit a sbalit Users, přejít přes Samples a přes ⌘O do dočasné složky. | Viditelný systémový svazek, žádné zduplikované kořeny. Přidat JPEG do dočasné složky mimo Image Preview a obnovit přes ⌘R. |
| Zátěž | Otevřít 10 000 obrázků, rychle scrollovat, přepnout složku a vrátit se. | Správné miniatury, návrat na předchozí řadu, žádný obsah z předchozí složky. Časy datové vrstvy změřit přes `make benchmark`. |
| Náhledy | Otevřít složku se stovkami velkých PNG. Skočit posuvníkem doprostřed a na konec, pak zpět nahoru. Přepnout do jiné složky a tlačítkem Back se vrátit. | Po návratu nahoru jsou všechny dlaždice vykreslené hned, bez prázdných míst. Návrat do navštívené složky neukáže Loading Photos ani prázdnou mřížku a obnoví pozici rolování. |
| Výběr, prohlížeč a hodnocení | Ohodnotit fotku, přejít do jiné složky a tlačítkem Back se vrátit. Šipkami měnit výběr v mřížce. Otevřít fotku, šipkami projít několik fotek při velikosti podle okna i ve skutečné velikosti a vrátit se do složky hluboko v seznamu. | Hvězdičky jsou po návratu vidět hned s mřížkou. Změna výběru nepohne stromem složek ani pozicí mřížky. Mezi fotkami v prohlížeči neproblikne Loading Photo. Mřížka se vrátí na místo prohlížené fotky. |
| Zavření okna | Otevřít druhé okno příkazem File > New Image Preview Window, vybrat v něm fotku, ohodnotit ji a okno zavřít. V prvním okně přejmenovat fotku ve stejné složce, aplikaci ukončit a spustit znovu. | Aplikace se otevře ve složce a s výběrem prvního okna. Zavřené okno už stav neukládá. |
| Start ze složky na externím disku | Otevřít složku na externím disku, aplikaci ukončit a spustit znovu. | Strom ukazuje složku pod kořenem jejího disku. Pod systémovým diskem není uzel Volumes. |
| HEIC a panel náhledu | Otevřít dočasnou složku s HEIC soubory, z toho jedním na výšku, a s jedním JPEG. Postupně vybrat fotky a jednu otevřít v detailu. | Mřížka, náhled i detail HEIC vykreslí. Titulek panelu zní `Preview: <název>`, druhý řádek ukazuje formát a rozměry podle zobrazení, například `HEIC · 900 × 1280`, a vpravo ikonu Photo Info. |
| Mezerník | Vybrat fotku, stisknout mezerník, v detailu ho stisknout znovu a podržet. | První stisk otevře detail, druhý vrátí k náhledům. Podržená klávesa pohledy nestřídá. Esc se chová jako dřív. Detail nemá v panelu nástrojů tlačítko Toggle Full Screen. |
| Oblíbené složky | Pravým tlačítkem na složce ve stromu zvolit Add to Favorites. Kliknout na oblíbenou složku. Aplikaci ukončit a spustit znovu. Pravým tlačítkem na oblíbené složce zvolit Remove from Favorites. | Nad Locations se objeví oddíl Favorites se složkou a klik ji otevře. Po restartu oblíbená složka zůstane. Po odebrání oddíl zmizí. U oblíbené složky nabízí strom Remove from Favorites. |
| Přetažení fotky | Přetáhnout náhled z dočasné složky do jiné aplikace, třeba do okna Finderu. Pak ho přetáhnout na jinou složku ve stromu a na oblíbenou složku, jednou zvolit Cancel a jednou Move. Zkusit přetáhnout ukázku a soubor z Finderu na složku ve stromu. | Jiná aplikace dostane kopii a originál zůstane, Koš přetažení odmítne. Složka pod kurzorem se orámuje a po puštění se zobrazí potvrzení Move Photo. Cancel nic nezmění, Move fotku přesune i s hodnocením. Ukázky a soubory odjinud složka nepřijme. |
| Spodní řádek | Otevřít mělkou složku a pak hluboko zanořenou složku v úzkém okně. | Cesta, počet fotek a posuvník jsou na jednom řádku. Krátká cesta začíná vlevo. Dlouhá se posouvá a ukazuje otevřenou složku, počet a posuvník zůstávají vidět. |
| Resize | Na kopii velké fotky zvolit z kontextové nabídky Resize. Projít předvolby a vlastní rozměr. Uložit jako novou fotku. Znovu otevřít, zvolit Replace original, jednou Cancel a jednou Replace. Zkusit fotku menší než 1024 px. | Karty ukazují výsledné rozměry a předvolby větší než fotka jsou vypnuté. Šířka a výška drží poměr stran a nejdou nad originál. Nová fotka má navržený název s rozměry a originál má stejné SHA-256. Replace se nejdřív zeptá, po potvrzení má soubor nové rozměry, stejný formát a stejné hodnocení, náhledy se překreslí a originál je v Koši. |
| Výběr fotek | V dočasné složce vybrat ⌘ tři fotky a z kontextové nabídky postupně zvolit Rename 3 Photos, Duplicate 3 Photos, Export 3 Photos do jiné složky, Resize 3 Photos s Replace originals, Move 3 Photos To a Move 3 Photos to Trash. Přetáhnout vybranou fotku na složku v postranním panelu. | Nabídka uvádí počet. Přejmenování dá `Název 1` až `Název 3` v pořadí mřížky. Export a Resize se zeptají na jednu složku, nebo po potvrzení nahradí originály. Přetažení se zeptá a přesune celý výběr. Delší běh ukáže průběh s tlačítkem Stop. |
| Rychlé akce | Z kontextové nabídky fotky zvolit Copy a vložit ve Finderu do jiné složky a do aplikace Preview (New from Clipboard). Vyzkoušet ⌘C v mřížce, Share, Show in Finder a Open With. Totéž s výběrem tří fotek. | Finder vloží kopie souborů, Preview obrázek. Share ukáže systémovou nabídku sdílení. Finder označí právě tyto soubory. Open With má výchozí aplikaci první a Image Preview v seznamu není. |
| Live Photos | Do dočasné složky dát Live Photo jako dvojici HEIC nebo JPEG a MOV se stejným názvem a k tomu obyčejnou fotku s nesouvisejícím klipem stejného názvu. Otevřít fotku v prohlížeči a přehrát video. Fotku přejmenovat, přesunout, duplikovat a dát do Koše, po každém kroku Undo. | Odznak má jen Live Photo. Tlačítko v prohlížeči přehraje video jednou přes fotku a zmizí u ostatních fotek. Oba soubory se přejmenují, přesunou, zkopírují i smažou spolu a Undo vrátí oba. Nesouvisející klip zůstane na místě. |
| RAW | Otevřít složku se soubory RAW z fotoaparátu (DNG, CR3, NEF, ARW). Projít mřížku a prohlížeč, zkusit Resize a Export. | Náhledy naskakují podobně rychle jako u JPEG. Prohlížeč ukáže vyvolaný snímek ve správné orientaci. Resize a Export uloží kopii v jiném formátu a Replace original není k dispozici. |
| Undo | Po každém příkazu z řádků Koš, Duplicate, Resize s Replace original, Rename, Move To a Výběr fotek zvolit Edit > Undo a pak Edit > Redo. | Nabídka Edit jmenuje příkaz, třeba Undo Move to Trash. Undo vrátí fotky z Koše, původní názvy, původní složku i původní soubor po Replace a kopie pošle do Koše. Redo příkaz zopakuje. SHA-256 vrácených originálů se nemění. |
| Export | Z kontextové nabídky HEIC fotky zvolit Export, projít formáty, exportovat do JPEG a do PNG. Jednou vypnout metadata. | Kvalita je vidět jen u JPEG a HEIC. Kopie má zvolený formát, plné rozměry a správnou orientaci. S metadaty obsahuje fotoaparát a datum, bez nich ne. Existující soubor dialog odmítne přepsat. Originál má stejné SHA-256. |
| Duplicate | Ohodnotit fotku a dvakrát zvolit Duplicate. Zkusit to u ukázky. | Vzniknou `Název copy` a `Název copy 2`, bajtově shodné s originálem a se stejným hodnocením. Výběr přejde na novou kopii. U ukázek je příkaz vypnutý. |
| Koš | Vybrat fotku v dočasné složce a stisknout Delete, jednou zvolit Cancel a jednou Move to Trash. Totéž z kontextové nabídky a s výběrem tří fotek. Zkusit ukázku. | Pokaždé se zobrazí potvrzení se jménem nebo počtem. Cancel nic nezmění. Po potvrzení fotky zmizí z mřížky, jsou v Koši a výběr přejde na následující fotku. U ukázek je příkaz vypnutý. |
| Nabídky a okno | Pravým tlačítkem kliknout na náhled a pak do panelu Preview. Kliknout na hvězdičku a na ikonu Photo Info v panelu. Dvakrát kliknout na složku ve stromu. Změnit velikost náhledů a zavřít okno červeným tlačítkem. Spustit znovu. | Obě nabídky jsou stejné a začínají View, Edit, Resize, Export, Duplicate. Panel Preview nemá nabídku tří teček a jeho tlačítka reagují. Dvojklik složku otevře a rozbalí, další ji sbalí. Zavření okna aplikaci ukončí a po spuštění mají náhledy stejnou velikost. |
| Sledování složky | Otevřít dočasnou složku a vybrat fotku. Ve Finderu do ní přidat fotku, jinou smazat, další přejmenovat a jednu přepsat jiným obrázkem. Přidat soubor do podsložky. | Mřížka se do vteřiny upraví bez ⌘R a výběr zůstane. Přepsaná fotka se překreslí. Soubor v podsložce mřížku nezmění. |
| Řazení | V dočasné složce s fotkami různého stáří, velikosti a typu projít v nabídce Sort všech pět klíčů a oba směry. Vybrat fotku, změnit řazení, přejít jinam a vrátit se, ukončit a spustit. | Pořadí odpovídá klíči, shodné fotky zůstávají podle názvu. Výběr se drží a mřížka na něj doroluje. Řazení přežije návrat do složky i restart. |
| Hledání | V Samples napsat do Search Names `424`, pak dvě slova a text bez výsledku. Ohodnotit výsledek, zvolit Show in Folder. Vyzkoušet ⌘F, Escape a křížek. Hledat ve velké složce s tisíci fotek v podsložkách. | Mřížka ukáže shody ze všech podsložek, stavový řádek jejich počet a složku vybrané fotky. Hodnocení i ostatní příkazy fungují nad výsledky. Show in Folder otevře složku fotky a vybere ji. Escape a křížek vrátí složku s původním výběrem. Výsledky se při psaní mění bez znatelného čekání. |
| Přenositelné hodnocení | V izolované kopii mimo testovací režim ohodnotit fotku v dočasné složce. Ve Finderu ji přesunout do jiné složky, přejmenovat a zkopírovat. Příkazem `xattr -w` změnit hodnocení jiné fotky v otevřené složce. | `mdls -name kMDItemStarRating` ukáže hodnocení. Po přesunu, přejmenování i u kopie aplikace ukáže stejné hvězdičky. Změna zvenčí se v mřížce projeví sama. SHA-256 fotky se nemění. |
| Série | Vybrat ⌘ dvě nesousední fotky a Shift rozsah pěti fotek. Otevřít prostřední dvojklikem. | Pořadí odpovídá mřížce, hranice série se nepřekročí, po Esc zůstane celý výběr. |
| Zoom | Zkontrolovat 100 % na 1280 × 900 a 64 × 64 px, oddálit, přiblížit, posunout, Fit, celá obrazovka zeleným tlačítkem okna, Esc, Esc. | Měřit fyzické pixely, ne body obrazovky. Oddálení nikdy nezvětší snímek. První Esc opustí celou obrazovku, druhý detail. |
| Hodnocení | Ohodnotit jeden ze tří JPEG, zkusit filtr pro tuto známku i nehodnocené, změnit hodnocení, vypnout filtr. | Výběr a počet v mřížce souhlasí. Hvězdičky se neprojeví v bajtech fotky. |
| EXIF | Porovnat informace ze známé testovací fotografie s orientací 6 a EXIF proti souboru bez EXIF. | Správné rozměry, fotoaparát a expozice, žádné údaje z předchozí fotky. |
| Soubory | Přejmenovat na existující jméno, potom na volné jméno. Přesunout do vedlejšího dočasného adresáře na stejném svazku. | Kolize ponechá oba soubory, úspěch zachová příponu, hodnocení a původní SHA-256. Ukázky v balíčku jsou chráněné. |
| Editor | Přepnout před/po, otočit, vymezit ořez tažením, změnit posuvníky, využít Undo, Redo a zrušit. | Soubor zůstane identický. Nesprávný nebo zrušený export nesmí poškodit cílový soubor. |
| Export | Uložit upravenou kopii do prázdné dočasné složky, ověřit přes ImageIO nebo sips a znovu otevřít v Image Preview. | Odpovídá formát, rozměry po otočení a ořezu i vizuální výsledek. Zkontrolovat kontrolní součet originálu a zda nezůstaly dočasné soubory. |
| Kolize | Připrav postradatelný cílový soubor s ověřenou zálohou v izolované složce. Při ukládání pod stejným názvem nejdřív zvol Cancel. Zopakuj a pouze u této testovací kopie potvrď Replace, pokud jej macOS nabídne. | Editor zachová úpravy, Image Preview odmítne přepsání, SHA-256 cíle odpovídá záloze. |
| Stejná složka | V detailu otoč snímek a exportuj jej jako JPEG do zdrojové složky. Stiskni Esc. | Mřížka obsahuje kopii i bez ruční obnovy, výběr zůstává na originálu. |
| Přerušení | Exportuj větší upravený snímek do prázdné dočasné složky jako PNG. Během exportu stiskni Cancel Export. | Editor zůstane otevřený s úpravami, SHA-256 originálu se nezmění a po dokončení rušení zůstane složka prázdná. Pokud export doběhne před kliknutím, zaznamenej test jako neověřený. |

## Poslední složka po restartu

Testovací režim `-ImagePreviewTestMode` relaci neukládá, proto se restart ověřuje na izolované kopii. Po `make build` spusť `Scripts/make-qa-app.sh`. Vznikne `.build/qa/Image Preview QA.app` s identifikátorem `local.image-preview.qa` a vlastní doménou nastavení, takže relace skutečné aplikace zůstane beze změny. Kopii spouštěj bez testovacího režimu příkazem `open -n ".build/qa/Image Preview QA.app"`. Uloženou složku přečteš z klíče `BrowserWindowState` příkazem `defaults export local.image-preview.qa -`. Po testu smaž doménu přes `defaults delete local.image-preview.qa` a složku `.build/qa`.

| Scénář | Kontrola |
|---|---|
| Běžný restart | Přepni do jiné složky, ukonči aplikaci přes ⌘Q a spusť ji znovu. Otevře se stejná složka se stejným výběrem. |
| Zavřené okno | Přepni složku, zavři okno přes ⌘W, ukonči aplikaci a spusť ji znovu. Otevře se stejná složka. |
| Smazaná složka | Ukonči aplikaci ve složce uvnitř dočasného adresáře a tu složku smaž. Po spuštění se otevře nejbližší existující nadřazená složka bez hlášení Couldn’t Open Folder a tlačítko Back je neaktivní. |
| Nepřipojený disk | Ulož relaci se složkou pod `/Volumes` na disku, který není připojený. Po spuštění zůstane hlášení Couldn’t Open Folder a uložená složka se nezmění. |
| Fotka z Finderu | Otevři přes macOS fotku z jiné složky, než je uložená, a ukonči aplikaci v detailu bez Esc. Po spuštění se otevře složka té fotky a fotka je vybraná. |
| Fotka z Finderu a smazaná složka | Smaž uloženou složku a spusť aplikaci otevřením fotky přes macOS. Detail zůstane otevřený na té fotce. |

## Otevření z Finderu

Použij dočasné kopie fotografií. Před testem si zaznamenej výchozí aplikaci pro JPEG a PNG. Neměň asociace.

| Scénář | Kontrola |
|---|---|
| Název a ikona | Finder a nabídka aplikace zobrazují Image Preview. Balíček má vlastní ikonu. |
| Registrace | Launch Services nabízí aplikaci pro JPEG i PNG. Výchozí aplikace zůstávají stejné. |
| Studený start | Otevři více vybraných obrázků přes macOS. Ověř jediné okno, všechny vybrané soubory a navigaci šipkami bez přimíchání dalších fotografií. |
| Běžící aplikace | Otevři samostatný soubor a pak dvojici z různých složek. Ověř zobrazení, navigaci a návrat přes Esc. |
| Ochrana úprav | Uprav dočasnou fotografii. Při otevření jiného obrázku přes macOS nesmí rozpracované úpravy zmizet. |
