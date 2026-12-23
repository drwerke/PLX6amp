# PLX6amp (sintesi in italiano)

Client non ufficiale, solo per la musica, compatibile con Plex Media Server, per iOS 6. Non affiliato a Plex, né approvato
o sponsorizzato da Plex. Il documento completo è [README.md](README.md) (inglese).

    make ipa tools                      # build/PLX6amp.ipa (OpenSSL 3.5.10) e l'aiuto per l'installazione
    make check                          # controlli sul pacchetto, sulle lingue e sui dati personali
    tools/phone_install.sh root@INDIRIZZO_DISPOSITIVO

La 0.4.0 (2026-12-24) è una **pre-release**, provata solo su un iPhone 3GS con iOS 6.1.6. Fatto con la 0.4.0: circa 40
minuti di FLAC, in gran parte a schermo bloccato, senza interruzioni, errori né crash; RAM 15-16,5 MB (17,2 con
equalizzatore e dissolvenza); decodifica 5-9% di CPU secondo il brano, equalizzatore circa 9%; una dissolvenza miscelata
in 245 ms; primo collegamento locale 70-98 ms, ripresi circa 35 ms; `tools/ssltest.c` con risultati identici al PC (148
certificati, 8 connessioni TLS 1.3); un ascolto conta una riproduzione sul server. Accesso, FLAC diretto, casuale globale
e uso fuori casa erano già stati provati con versioni precedenti.

**Mai provati su dispositivo:** download offline, modifica delle playlist, indice alfabetico, generi e decenni,
livellamento del volume, voti, timer di spegnimento, conversione MP3 nella forma attuale, 0.4.0 su rete mobile, iPad e
armv7s. Il messaggio mostrato premendo play mentre il server è ancora in ricerca è solo compilato.

## Prove sul telefono (prima il 3GS, in ordine di rischio)

In caso di problema: Impostazioni → Diagnostica (in inglese).

| # | Prova | Risultato atteso | Stato |
|---|---|---|---|
| 1 | Aggiorna sopra la 0.2.0 | accesso, server, coda e posizione restano | da verificare |
| 2 | Ascolta FLAC e MP3 convertiti per 10 minuti, anche a schermo bloccato (il livellamento è nuovo, nel percorso audio) | nessun crash, fruscio, scatto o salto di volume a metà brano | in parte: FLAC fatto (40 min); MP3 convertiti da fare |
| 3 | Libreria senza tag ReplayGain: confronta il volume con la 0.2.0 | identico | da fare |
| 4 | Brani con ReplayGain, mescolati ad altri senza; poi le tre modalità in Impostazioni | volumi allineati; il livello dei brani senza dati cambia solo dal brano dopo il primo con dati | da fare |
| 5 | Scarica un album in originale e uno in MP3 320 mentre ascolti in streaming | audio senza interruzioni; lo scaricamento aspetta se il buffer è basso; segni di avanzamento corretti | da fare |
| 6 | Modalità aereo, riapri l'app | si apre "Download"; album, copertine e ricerca della posizione nel brano funzionano | da fare |
| 7 | File scaricati (FLAC e MP3 convertito) con livellamento attivo | stesso volume che in streaming, anche riprendendo a metà brano | da fare |
| 8 | Scarica con schermo bloccato senza musica; poi oltre 10 minuti | continua circa 10 minuti, poi pausa; riprende riaprendo | da fare |
| 9 | Stacca la rete o chiudi l'app a metà scaricamento | riprende (originale) o ricomincia (convertito), nessun file rotto | da fare |
| 10 | Limite di spazio basso; poi "Elimina tutti i download" | avviso una volta, la coda si ferma; lo spazio si libera | da fare |
| 11 | Timer di spegnimento a 15 minuti e "fine brano", a schermo bloccato, anche con file scaricati e download in corso | sfuma e va in pausa; il brano dopo non parte; i download non si fermano subito | da fare |
| 12 | Ascolti fatti senza rete, poi torna la rete | risultano sul server una volta sola | da fare |
| 13 | Cuore e stelle in riproduzione; riga Preferiti; scarica Preferiti | voto sul server; elenco corretto; scaricati come una playlist | da fare |
| 14 | Cambia un voto in modalità aereo | messaggio chiaro, il cuore torna com'era | da fare |
| 15 | "Vai all'album" e "Vai all'artista" con e senza rete | pagina giusta; senza rete l'album scaricato, altrimenti un messaggio | da fare |
| 16 | Menu dei brani, album, playlist, artisti (pressione lunga) | ogni voce fa quello che dice; "Annulla" è in fondo | da fare |
| 17 | Chiudi l'app con una coda mista (scaricati e no) e riapri | stessa coda e posizione, in pausa | da fare |
| 18 | Home: righe di copertine, scorrimento, "Vedi tutti" | fluido | fatto con la 0.2.0; da ripetere |
| 19 | "Riproduzione casuale di tutta la musica", poi 30 minuti a schermo bloccato | brani sempre nuovi, nessuna interruzione | con la 0.2.0; da ripetere |
| 20 | Casuale: riproduci dopo, riordina, ripeti, salta; chiudi e riapri | la coda resta coerente | da fare |
| 21 | Stacca la rete 1 minuto durante il casuale | finita la coda aspetta, poi continua | da fare |
| 22 | Menu → Brani: i quattro ordinamenti ("Artista" non è verificato sul server) | elenco a pagine; la coda continua dai successivi | da fare |
| 23 | Pagina artista → Casuale | tutti i brani senza ripetizioni, poi si ferma | da fare |
| 24 | Le cinque lingue (specie tedesco e francese), Impostazioni → Licenze | nessun testo tagliato; la licenza scorre | da fare |
| 25 | Ascolta un brano fino in fondo e guarda il server | risulta ascoltato; controlla se il conteggio sale di 1 o di 2 | fatto: conta 1 |
| 26 | Cambio Wi-Fi / rete mobile durante ascolto e download | l'ascolto continua; i download aspettano il Wi-Fi | da fare |
| 27 | 0.4.0: equalizzatore spento e dissolvenza disattivata | suono identico alla 0.3.0; Diagnostica: "equaliser CPU 0.0%" | da fare |
| 28 | Muovi i cursori e cambia preimpostazione durante l'ascolto, anche con bassi al massimo | effetto immediato, senza clic né distorsione; schermata usabile col dito | in parte: equalizzatore usato; clic e distorsione da annotare |
| 29 | Tutte le bande mosse, 15 minuti a schermo bloccato con download in corso; leggi Diagnostica | nessuno scatto né buco; annota "equaliser CPU" (stima 3-6%) e "decoder CPU" | in parte: CPU 9% (decoder 5-9%); con download da fare |
| 30 | Dissolvenza 6 s in casuale e in playlist | sfuma senza buchi né salti di volume; titolo, copertina e blocco schermo cambiano a metà; ascolto contato una volta | in parte: una sola dissolvenza, senza interruzioni |
| 31 | Dissolvenza attiva, album in ordine (anche con due dischi) e "ripeti uno" | nessuna dissolvenza, passaggio senza pause | da fare |
| 32 | Durante la dissolvenza e poco prima: pausa, avanti, indietro, cerca, casuale sì/no, riordina la coda | nessun brano doppio o sbagliato | da fare |
| 33 | Timer "fine brano" con dissolvenza attiva | il brano finisce intero, il successivo non si sente | da fare |
| 34 | Rete lenta o staccata vicino alla fine di un brano; file scaricati | passaggio normale senza dissolvenza se la rete non basta; con i file scaricati sfuma | da fare |
| 35 | Dissolvenza 12 s su rete mobile con MP3 convertiti | nessun underrun nuovo in Diagnostica; memoria stabile | da fare |

### 0.4.0: indice, playlist, generi e decenni (tutte da fare)

1. Artisti, Album e Brani (ordine per titolo): l'indice a destra porta subito alla lettera; scorrerlo col dito deve
   restare fluido sul 3GS. Prova anche «#» e una lettera non latina, se ne hai. Con meno di 30 elementi non compare.
2. Playlist: «+» con dei brani in coda, poi rinomina, elimina (con conferma) e «Aggiungi a playlist…» da un brano,
   un album e In riproduzione. Dentro una playlist: «Modifica» per togliere e riordinare; controlla dal web che il
   server abbia gli stessi brani nello stesso ordine.
3. Le playlist smart non devono offrire modifiche.
4. Togli la rete e prova a rimuovere o spostare un brano: deve comparire l'errore e tornare l'ordine di prima.
5. Playlist scaricata: modificala e scegli «Aggiorna download».
6. Generi e Decenni: elenco, album, «Casuale»; chiudi e riapri l'app, il casuale deve riprendere.
