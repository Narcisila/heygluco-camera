# HeyGluco Camera 1.1.0

<img src="Sources/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="104" alt="HeyGluco Camera"> <img src="Sources/Resources/Gluco.png" width="88" alt="Gluco">

## Screen • beta 1.1.0

Necesită iOS 27 pe iPhone. Modurile de cameră păstrează ținta minimă iOS 18. Pentru compilare folosește Xcode 27.2 și XcodeGen. Workflow-urile folosesc runnerul GitHub `xcode-27`. Verifică întâi CI pe `feature/screen-recording`. Distribuția manuală în TestFlight rămâne pe main după integrarea modificărilor. Se păstrează mediul TestFlight și cheile existente.

### Prima filmare

1. Pornește Nu deranjați, închide aplicațiile care afișează date personale și folosește un exemplu fără informații medicale. Pregătește aplicația pe care vrei să o demonstrezi. iOS poate include ecranul principal, selectorul de aplicații și notificări în înregistrare.
2. Alege Solo, 1080p, 30 fps. Dezactivează Save Original Streams. Activează Gluco on video dacă vrei mascota. Începe filmarea și vorbește cinci secunde.
3. Apasă Screen. În dialogul iOS alege întregul ecran și activează microfonul. Așteaptă mesajul „Swipe up”. Glisează în sus și deschide aplicația de prezentat. Pentru trecere directă la ultima aplicație poți glisa orizontal pe bara de jos.
4. Prezintă aplicația timp de 10 secunde. Revino în HeyGluco Camera. Așteaptă revenirea imaginii și a cronometrului roșu, apoi continuă filmarea. Poți comuta între camere ca în Solo.
5. Oprește filmarea și păstrează aplicația deschisă până se termină exportul. Verifică în Poze că ai un singur film cu trei secvențe și vocea se aude în fiecare. Dacă montajul eșuează, aplicația încearcă să salveze separat segmentele disponibile.

### Limitele primei versiuni

O singură secvență Screen pe filmare. Microfonul înregistrează vocea în fiecare segment. Pauza de pregătire și relansarea camerei nu sunt înregistrate. Fă o pauză în vorbire la ambele treceri. Cronometrul camerei repornește la revenire. Sunetul intern al altor aplicații este dezactivat. Conținutul protejat poate apărea negru.

Înregistrarea ecranului se scrie doar după trecerea în fundal. Captura se închide la revenire. iOS controlează animațiile de tranziție și indicatorii de confidențialitate. Menține aceeași orientare a telefonului. Clipurile combinate sunt exportate la 1080p, 30 fps. Imaginea ecranului se încadrează integral, cu margini dacă proporțiile diferă. Este necesar spațiu pentru segmente și export.

### Verificare pe iPhone 15 și 15 Pro

- Anulează dialogul iOS. Filmarea de cameră trebuie să continue. Repetă cu microfonul oprit și urmărește mesajul.
- După aprobarea iOS, apasă Back to camera înainte de swipe. Verifică păstrarea filmării inițiale.
- Repetă fluxul complet cu și fără Gluco. Verifică vocile, orientarea, sincronizarea, marginile, absența panoului HeyGluco și revenirea la cameră. Nu folosi date reale în teste.
- Încearcă oprirea capturii din indicatorul iOS. Verifică revenirea și salvarea. Repetă filmarea obișnuită Solo și PiP fără Screen.
- Testele automate verifică geometria, filtrarea cadrelor și afișarea butonului. Captura altor aplicații, microfonul și exportul cu surse reale necesită test pe telefon.

## Filmare

Implicit, Solo pornește cu camera frontală. Începe filmarea și apasă butonul cu săgeți pentru a alterna între camera frontală și cea din spate. Ambele camere rămân active. În Solo se vede o singură imagine, atât pe ecran, cât și în clipul compus. Celelalte două moduri sunt Front + PiP și Rear + PiP. Dacă aveai salvat un mod cu ecran împărțit, acesta revine la Solo. În orientare orizontală, modurile se aleg din meniul de lângă butonul de comutare.

În Settings, activează **Gluco on video** pentru a include mascota statică în colțul dreapta jos al clipului compus. Aceasta ocupă 15% din latura scurtă. Pentru un singur fișier lasă **Save Original Streams** oprit. Dacă alegi să salvezi și originalele, ambele camere vor fi salvate separat, fără mascotă, inclusiv în Solo. Migrarea din 1.0.0 resetează modul, camera inițială și salvarea originalelor la Solo, Front și Off. Celelalte preferințe se păstrează.

## Testare

1. Rulează CI pe GitHub. Pentru instalare, pornește HeyGluco Camera - TestFlight pe main cu Upload to TestFlight activat și aprobă deployment-ul după verificarea modificărilor.
2. Pe iPhone 15 și 15 Pro, testează 1080p/30 în portret și orizontal. Numără continuu, treci față → spate → față la intervale de cinci secunde. Verifică în Poze că ai un singur clip, fără PiP, cadre negre, pauze sau decalaj audio.
3. Repetă cu Gluco activat, apoi verifică ambele moduri PiP. Verifică separat 4K doar dacă telefonul îl permite.

## Proiect

iOS 18+, Swift 6, XcodeGen. Din rădăcina proiectului pe Mac, rulează `xcodegen generate`, apoi `open DualCamStudio.xcodeproj`. Modulul și schema Xcode rămân DualCamStudio pentru compatibilitate cu automatizările. Fișierele din docs descriu versiunea originală. Scripturile originale de generare a iconiței pot înlocui grafica HeyGluco.

Adaptat din [DualCam Studio](https://github.com/mrsathyasankar/dualcam-studio), © 2026 Sathya Sankar, [licență MIT](LICENSE). Grafica HeyGluco a fost furnizată separat.
