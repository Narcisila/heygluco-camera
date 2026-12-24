# HeyGluco Camera 1.0.1

<img src="Sources/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="104" alt="HeyGluco Camera"> <img src="Sources/Resources/Gluco.png" width="88" alt="Gluco">

## Filmare

La prima pornire după actualizare, modul Solo afișează camera frontală. Începe filmarea și apasă butonul cu săgeți pentru a alterna între camera frontală și cea din spate. Ambele camere rămân active. În Solo se vede o singură imagine, atât pe ecran, cât și în clipul compus. Celelalte patru moduri păstrează PiP și ecranul împărțit. În orientare orizontală, modurile se aleg din meniul de lângă butonul de comutare.

În Settings, activează **Gluco on video** pentru a include mascota statică în colțul dreapta jos al clipului compus. Aceasta ocupă 15% din latura scurtă. Pentru un singur fișier lasă **Save Original Streams** oprit. Dacă alegi să salvezi și originalele, ambele camere vor fi salvate separat, fără mascotă, inclusiv în Solo. Migrarea din 1.0.0 resetează modul, camera inițială și salvarea originalelor la Solo, Front și Off. Celelalte preferințe se păstrează.

## Testare

1. Rulează CI pe GitHub. Pentru instalare, pornește HeyGluco Camera - TestFlight pe main cu Upload to TestFlight activat și aprobă deployment-ul după verificarea modificărilor.
2. Pe iPhone 15 și 15 Pro, testează 1080p/30 în portret și orizontal. Numără continuu, treci față → spate → față la intervale de cinci secunde. Verifică în Poze că ai un singur clip, fără PiP, cadre negre, pauze sau decalaj audio.
3. Repetă cu Gluco activat, apoi verifică PiP și modurile împărțite. Verifică separat 4K doar dacă telefonul îl permite.

## Proiect

iOS 18+, Swift 6, XcodeGen. Din rădăcina proiectului pe Mac, rulează `xcodegen generate`, apoi `open DualCamStudio.xcodeproj`. Modulul și schema Xcode rămân DualCamStudio pentru compatibilitate cu automatizările. Fișierele din docs descriu versiunea originală. Scripturile originale de generare a iconiței pot înlocui grafica HeyGluco.

Adaptat din [DualCam Studio](https://github.com/mrsathyasankar/dualcam-studio), © 2026 Sathya Sankar, [licență MIT](LICENSE). Grafica HeyGluco a fost furnizată separat.
