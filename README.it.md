# PLX6amp (sintesi in italiano)

Client non ufficiale, solo per la musica, compatibile con Plex Media Server, per iOS 6. Non affiliato a Plex, né approvato
o sponsorizzato da Plex. Il documento completo è [README.md](README.md) (inglese).

    make ipa tools                      # build/PLX6amp.ipa (OpenSSL 3.5.10) e l'aiuto per l'installazione
    make check                          # controlli sul pacchetto, sulle lingue e sui dati personali
    tools/phone_install.sh root@INDIRIZZO_DISPOSITIVO

OpenSSL si costruisce con la ricetta di [openssl-ios6](https://github.com/drwerke/openssl-ios6), al commit completo
fissato in `tools/openssl-ios6.pin`: la scarica `tools/setup_toolchain.sh` (senza rete: `OPENSSL_IOS6_DIR=/cartella` con
una copia locale di quel commit). Per i test sul PC: `tools/openssl_ios6.sh host asan`, poi `make test`.

La 0.7.0 (2026-12-30) è una **pre-release**: nuova disposizione per iPad in orizzontale (menu, libreria, colonna con
«In riproduzione» e coda), lettore a tutto schermo, voti senza rete, indice alfabetico corretto. Su un iPad 4 (iOS 6.1.3)
la variante dimostrativa ha fatto il giro delle schermate senza errori, e coda, barra e rotazione sono state provate a
mano. Tutto schermo, righe intere nella coda, indice corretto e voti senza rete non sono ancora provati su un dispositivo.

La 0.4.0 (2026-12-24) è stata provata solo su un iPhone 3GS con iOS 6.1.6. Fatto con la 0.4.0: circa 40
minuti di FLAC, in gran parte a schermo bloccato, senza interruzioni, errori né crash; RAM 15-16,5 MB (17,2 con
equalizzatore e dissolvenza); decodifica 5-9% di CPU secondo il brano, equalizzatore circa 9%; una dissolvenza miscelata
in 245 ms; primo collegamento locale 70-98 ms, ripresi circa 35 ms; `ssltest` (il programma di prova della ricetta di OpenSSL) con risultati identici al PC (148
certificati, 8 connessioni TLS 1.3); un ascolto conta una riproduzione sul server. Accesso, FLAC diretto, casuale globale
e uso fuori casa erano già stati provati con versioni precedenti.

Download provati sul 3GS: scaricamento e ascolto senza rete. Su un iPad 4 (iOS 6.1.3, armv7s) una sola breve sessione con la
0.4.0: accesso, collegamento locale e ascolto, senza crash.

Sul 3GS la 0.5.0 è stata aperta con ascolto FLAC e senza crash; cronologia confermata con un server vero. Testi, statistiche
e le altre schermate nuove sono state viste solo con il server dimostrativo.

**Non ancora confermati su dispositivo:** ascolto lungo con la radio e nuova pagina artista (0.6.0), equalizzatore NEON su armv7s, il selettore d'uscita (0.5.1), testi da un server vero, statistiche su una libreria vera,
scorrimento della copertina, ricerca nei download, modifica delle playlist, indice alfabetico, generi e decenni,
livellamento del volume, voti, timer di spegnimento, conversione MP3 nella forma attuale, uso su rete mobile dalla 0.4.0 in poi. Il messaggio mostrato premendo play mentre il server è ancora in ricerca è solo compilato.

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
| 14 | Cambia un voto in modalità aereo, poi torna in rete | il voto resta e arriva al server | da fare |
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

### 0.5.0: testi, copertina, ricerca nei download, cronologia (tutte da fare)

1. In riproduzione, brani con `.lrc`, con `.txt` e senza testo: riga evidenziata, scorrimento a mano (riprende dopo 4 s),
   tocco su una riga; anche con MP3 convertito e, per un brano scaricato, senza rete.
2. Copertina trascinata di lato: inizio e fine della coda, dopo 3 s (riavvia il brano), casuale, ripetizione, cursore.
3. Scaricati: scrivere nel campo di ricerca (la tastiera resta), accenti e più parole, poi riproduci, coda, rimuovi.
4. Cerca in modalità aereo e al ritorno della rete; anche con il server spento e il Wi-Fi attivo.
5. Cronologia: solo i propri ascolti, giorni e orari giusti; un ascolto fatto senza rete compare?
6. Statistiche: quattro periodi, tempo di lettura, RAM, annullamento, riapertura senza rete.
7. Tutto anche su iPad nei due orientamenti.

### 0.5.1: uscita audio (da fare)

1. In riproduzione: il pulsante compare solo con un altro dispositivo disponibile (AirPlay o Bluetooth); scegli l'uscita.
2. Spegni quel dispositivo durante l'ascolto: la musica va in pausa. Ripeti durante una telefonata: non deve ripartire da sola.
3. Torna a «iPhone» dal menu; prova anche su iPad ruotato e con VoiceOver.

### 0.6.0: equalizzatore, radio, pagina artista (tutte da fare)

1. `make eqbench` sul 3GS: fatto, `SAME`; 10 bande da 8,5% a 2,2% di CPU. Da ripetere se cambia `src/mp_eq.c`.
2. Equalizzatore acceso con 10 bande: stesso suono di prima; Diagnostica: "equaliser CPU" molto sotto il 9%.
3. «Avvia radio» da brano, album, artista e genere: artisti alternati, nessuna ripetizione; un'ora a schermo bloccato.
4. «Continua con la radio» alla fine di un album; con ripetizione o timer «fine brano» non deve proseguire.
5. «Ferma radio»: la coda resta e non riparte. Chiudi e riapri: la radio riprende. Modalità aereo con e senza download.
6. Pagina artista: con molti album, senza biografia, scorrendo durante il caricamento, senza rete, iPad ruotato.

### 0.6.1: avvio dei brani (tutte da fare)

1. FLAC, attendere 30 s, «avanti» con il disco del server occupato: suono subito; nel diario "first sound after … (prepared)".
2. «Prepara il brano successivo» spento: come prima; dopo 5 s senza suono compare «Il server risponde lentamente…».
3. Cambiare qualità durante un FLAC: l'indicazione del formato non cambia fino a un brano aperto dopo.
4. Passaggi senza pause, dissolvenza, un'ora a schermo bloccato: RAM e "late audio callback" nel diario.

### 0.6.2: formato compresso AAC (320 e 192 dall'inizio: fatto sul 3GS; il resto da fare)

1. Impostazioni, «Formato compresso» AAC e qualità 192: avviare un FLAC. L'indicazione deve dire «FLAC convertito in AAC 192».
2. Saltare a metà, lasciar passare al brano dopo, ripetere fuori casa.
3. Nel diario la riga "decision (AAC asked)" dice contenitore e codec scelti dal server; "asking MP3" indica il ripiego.
4. Tornare a MP3: tutto come nella 0.6.1.

### 0.6.5: download in AAC (in parte)

Fatto sul 3GS il 2026-12-29: tre brani FLAC scaricati in AAC 256 da un server vero e ascoltati in modalità aereo; 14 avvii e
spostamenti, suono entro 0,5 s, nessun errore. Confermata poi sul 3GS la precisione del punto dopo uno spostamento.
Restano da fare: passaggio naturale al brano dopo, dissolvenza, livellamento e i punti 4 e 5.

1. Impostazioni, Download, «Formato compresso» AAC: le voci di qualità diventano «AAC …». Lo streaming non cambia.
2. Scaricare un album FLAC a 256: nel diario "decision (AAC asked)"; segni di avanzamento fino a ✓.
3. In modalità aereo: ascolto, avanti e indietro con la barra del tempo (il punto deve essere giusto), durata, passaggio al
   brano dopo, dissolvenza, volume livellato.
4. Con brani MP3 già scaricati: restano com'erano e si ascoltano.
5. Chiudere l'app a metà di un download AAC e riaprirla: riparte e finisce in AAC.

### 0.6.3: spostarsi dentro un FLAC (fatto sul 3GS: 0,9-1,4 s, passaggio al brano dopo senza pause)

1. Spostarsi con la barra del tempo: avanti, indietro, vicino alla fine, più volte di seguito. Nel diario "seek: N requests, K KB, M ms".
2. Cambiare brano mentre si sta spostando: immediato.
3. Lasciar finire il brano dopo uno spostamento: passaggio senza pause.

### 0.7.0: iPad, voti senza rete, indice (tutte da fare)

1. iPad in orizzontale: la coda nella colonna mostra righe intere, anche con il brano corrente tra gli ultimi.
2. Pulsante in alto nella colonna: tutto schermo con e senza testo; chiusura con il pulsante e ruotando in verticale;
   voto, menu «…» e uscita audio da lì.
3. Brani ordinati per titolo, iPad e iPhone: l'indice non copre «Riproduci casuale» né gli ordinamenti.
4. Voti senza rete: cuore e stelle in modalità aereo, chiudi e riapri, torna in rete e controlla sul server.

