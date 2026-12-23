# PLX6amp (sintesi in italiano)

Client non ufficiale, solo per la musica, compatibile con Plex Media Server, per iOS 6. Non affiliato a Plex, né approvato
o sponsorizzato da Plex. Il documento completo è [README.md](README.md) (inglese).

    make ipa tools                      # build/PLX6amp.ipa e l'aiuto per l'installazione
    make check                          # controlli sul pacchetto, sulle lingue e sui dati personali
    tools/phone_install.sh root@INDIRIZZO_DISPOSITIVO

Home, casuale globale e ascolto in background sono già stati usati su un iPhone 3GS; il resto è da provare.

## Prove sul telefono (prima il 3GS)

In caso di problema: Impostazioni → Diagnostica (in inglese).

| # | Prova | Risultato atteso |
|---|---|---|
| 1 | Aggiorna sopra la 0.1.0 | accesso, server, coda e posizione restano |
| 2 | Apri l'app | la Home compare subito (dalla seconda volta), le righe si completano una alla volta |
| 3 | Scorri le righe in orizzontale e la pagina in verticale | scorrimento fluido, copertine solo dove serve |
| 4 | "Vedi tutti" su ogni riga; pressione lunga su una copertina | elenco completo; menu riproduci / dopo / in coda |
| 5 | "Riproduzione casuale di tutta la musica" | audio in 1-2 secondi in rete locale; la coda si riempie |
| 6 | Lascia andare a schermo bloccato per 30 minuti | brani sempre nuovi, nessuna interruzione |
| 7 | Durante il casuale: riproduci dopo, riordina, ripeti, salta molti brani | la coda resta coerente |
| 8 | Chiudi l'app dal multitasking durante il casuale e riapri | stessa coda in pausa; riprendendo continua il casuale |
| 9 | Stacca la rete 1 minuto durante il casuale | finita la coda aspetta, poi continua |
| 10 | Menu → Brani: i quattro ordinamenti, scorrimento lungo, tocco su un brano | elenco a pagine; la coda continua dai successivi |
| 11 | Ordinamento "Artista" | elenco ordinato per artista (ordinamento non verificato sul server) |
| 12 | Pagina artista → Casuale | tutti i brani dell'artista, senza ripetizioni, poi si ferma |
| 13 | Impostazioni → Lingua: le cinque lingue, con riavvio dell'app | testi tradotti, niente tagli vistosi (specie tedesco e francese) |
| 14 | Impostazioni → Licenze: GPL | si apre subito e scorre fluido |
| 15 | Ascolta un brano fino in fondo e guarda il server | risulta ascoltato; controlla se il conteggio sale di 1 o di 2 |
| 16 | Riproduzione, salto, cambio Wi-Fi / rete mobile | come nella 0.1.0 |
