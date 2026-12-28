# Fordítás

Mac, Xcode 27, [xcodegen](https://github.com/yonaskolb/XcodeGen) és egy [BKK OpenData](https://opendata.bkk.hu) API-kulcs kell hozzá.

```sh
brew install xcodegen
echo 'BKK_API_KEY=a-te-kulcsod' > .env
scripts/make-secrets.sh
xcodegen && open VeszBusz.xcodeproj
```

Így a szimulátorban elindul. Saját iPhone-hoz a `scripts/make-ipa.sh` készít telepíthető fájlt a `build` mappába.

Két kulcs a VezBusz saját szerveréhez tartozik, ezért nincs a repóban. Nélkülük is lefordul és fut az app:

| Hiányzó kulcs | Ami kimarad |
|---|---|
| `CONFIG_KEY` | Élő megosztás és közös út indítása, a vonatok bővebb keresése, a fedélzeti szolgáltatások és a külföldi megállók. |
| `FIREBASE_API_KEY`, `GOOGLE_CLIENT_ID` | Bejelentkezés, szinkron, ismerőslista és hibajelentés. |

A logika tesztjei Linuxon is futnak: `scripts/core-test.sh test`.
