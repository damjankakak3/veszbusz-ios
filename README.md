<p align="center">
  <img src="docs/kepek/fejlec.png" width="100%" alt="VezBusz, most már iPhone-ra is">
</p>

<p align="center">
  <a href="../../releases/latest"><img src="docs/ikonok/gomb-letoltes.svg" height="44" alt="Letöltés"></a>&nbsp;
  <a href="#telepítés"><img src="docs/ikonok/gomb-telepites.svg" height="44" alt="Telepítés"></a>&nbsp;
  <a href="../../issues"><img src="docs/ikonok/gomb-hiba.svg" height="44" alt="Hiba jelentése"></a>
</p>

Az [androidos VezBusz](https://vezbusz.xtn.hu) mostantól iPhone-ra is megvan. Külön az iPhone-hoz készült, ezért a zárolási képernyőn, a Dynamic Islandben és a widgetekben is ott van.

A megállóban megmutatja, mikor jön a busz, a villamos, a metró vagy a vonat, és mennyit késik. Ha felszálltál, végigkísér az úton, és jelez, mielőtt le kell szállnod. A mindennapi útjaidat elmentheted, így reggel egy pillantással látod, merre érdemes elindulni.

Ingyenes, nincs benne reklám, és bejelentkezni sem kell hozzá. Budapesten és a vonatoknál élő adatokkal dolgozik, az ország többi részén a menetrenddel.

## Mit tud

<table>
  <tr>
    <td width="136" align="center"><img src="docs/ikonok/indulasok.svg" width="112" alt=""></td>
    <td><b>Indulások</b><br>Mikor jön a következő, és mennyit késik. A kedvenc megállóid megnyitáskor rögtön ott vannak, net nélkül pedig az utoljára letöltött idők látszanak.</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/ikonok/kovetes.svg" width="112" alt=""></td>
    <td><b>Követés</b><br>Ha felszálltál, a zárolási képernyőn és a Dynamic Islandben látod, hol jársz. Leszállás előtt jelez a telefon.</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/ikonok/rutinok.svg" width="112" alt=""></td>
    <td><b>Rutinok</b><br>A mindennapi útjaidhoz. Egyszer felveszed az összes utat, amerre mehetsz, és utána mindig látod, most melyikkel érdemes elindulni.</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/ikonok/tervezes.svg" width="112" alt=""></td>
    <td><b>Útvonaltervezés</b><br>Onnan, ahol épp vagy, bármelyik megállóhoz, sétával és átszállással együtt.</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/ikonok/vonatok.svg" width="112" alt=""></td>
    <td><b>Vonatok</b><br>Az összes úton lévő MÁV-vonat: merre jár, mennyit késik, és viheted-e rá a biciklidet.</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/ikonok/megosztas.svg" width="112" alt=""></td>
    <td><b>Megosztás</b><br>Küldj egy linket, és a másik látja, mikor érsz oda. A pontos helyzeted nem látszik.</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/ikonok/widgetek.svg" width="112" alt=""></td>
    <td><b>Widgetek</b><br>A kezdőképernyőre, a zárolási képernyőre és a vezérlőközpontba. Kiválaszthatod, melyik járat és melyik irány érdekel.</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/ikonok/szinkron.svg" width="112" alt=""></td>
    <td><b>Szinkron</b><br>Google-fiókkal a kedvenceid és a rutinjaid a többi telefonodon is ott vannak, az <a href="https://vezbusz.xtn.hu">androidos VezBuszban</a> is.</td>
  </tr>
</table>

<p align="center">
  <img src="docs/kepek/kepernyok.png" width="100%" alt="Az app képernyői">
</p>

## Telepítés

iOS 18 vagy újabb kell hozzá, és egy számítógép, mert az app nincs fent az App Store-ban.

1. Töltsd le az `.ipa` fájlt a [legújabb kiadásból](../../releases/latest).
2. Tedd fel a számítógépre az [iloadert](https://github.com/nab138/iloader). Windowson az iTunes is kell mellé.
3. Csatlakoztasd az iPhone-t, jelentkezz be az iloaderben az Apple ID-ddal, és az „IPA importálása” gombbal válaszd ki a letöltött fájlt.
4. Ha a telefon nem engedi elindítani az appot, a Beállításokban két helyen kell engedélyezni: Általános > VPN és eszközkezelés, illetve Adatvédelem és biztonság > Fejlesztői mód.

Ingyenes Apple ID-val az app hét napig indul el, utána újra fel kell tenni. Telepítsd egyszerűen a régi fölé, így a kedvenceid megmaradnak.

Az IPA nincs fejlesztői tanúsítvánnyal aláírva, telepítéskor az iloader, a SideStore vagy az AltStore írja alá a saját Apple ID-ddal. A widget miatt két App ID-t foglal.

## Jó tudni

Ha egy ismerősöd közös útra hív, az iPhone-ra nem jön róla értesítés. Ha ő is iPhone-t használ, kérd el tőle a meghívó linket, és illeszd be az Úton fülön. Androidos ismerős közös útját iPhone-on csak nézni lehet, belépni nem.

A kedvenc megállóid forgalmi zavarairól az app később szól, mint az androidos. Az is lehet, hogy hosszú úton a követés meríti az akkut, ez még nincs kimérve.

## Az adataidról

Bejelentkezés nélkül a kedvenceid, a rutinjaid és az utazásaid a telefonon maradnak. Ha bejelentkezel, a legutóbbi kereséseiddel együtt felkerülnek a VezBusz szerverére, így a másik telefonodon is meglesznek.

A helyzetedet a közeli megállókhoz és a járat felismeréséhez a BKK szervere kapja meg, a tervezéshez pedig a VezBuszé. A tervező az Apple-től kérdezi meg az utca nevét, ezért olyankor az Apple is megkapja a helyzetedet. A keresett szöveg a BKK-hoz és a VezBusz szerverére mehet, a vonatok adatai pedig egy harmadik forrásból jönnek.

Ha megosztasz egy utat, a link birtokában bárki látja a járatot, a megállókat az időkkel, és azt, hol tart az út. Közös úton a megadott nevedet is. A pontos helyzeted nincs benne.

A megnyitott megállók azonosítóját is megkapja a VezBusz szervere, mert onnan jönnek a szokásos késések. Amíg az app nyitva van, ötpercenként elküld egy véletlenszerű azonosítót, a verziószámot és azt, hogy be vagy-e jelentkezve.

A részletek az [adatvédelmi tájékoztatóban](https://vezbusz.xtn.hu/privacy) vannak.

<br>

<sub>Az indulások a BKK FUTÁR rendszeréből jönnek. A VezBusz nem a BKK, a MÁV vagy a Volánbusz hivatalos alkalmazása. Aki maga fordítaná le, a <a href="docs/FORDITAS.md">fordítási leírásban</a> talál segítséget.</sub>
