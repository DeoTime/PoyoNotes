# A notes server of your own

The iPad app sends its notebooks here, as pages to read and as files to bring them back from. A desktop opens the same address in a browser and reads them, with search, homework, wrong questions and flashcards, and keeps a copy for when it is offline.

One container, Node 24 and nothing else: no packages, no build. Notes stay in one data volume.

| Folder | |
| --- | --- |
| `src/` | The server and its admin command |
| `web/` | The desktop viewer, served as it is |
| `worker/` | The Cloudflare Worker that makes the server reachable without opening a port |
| `tools/` | A pretend iPad that fills a server with sample notes |
| `test/` | `node --test` |

## Start the server

On a machine with Docker, in this folder:

```sh
docker compose up -d --build
docker compose ps          # says "healthy" after a few seconds
```

It listens on `127.0.0.1:8080` of that machine only. Settings go in a file named `.env` beside `compose.yaml`:

| Setting | Without it | |
| --- | --- | --- |
| `SERVER_NAME` | `Notes` | What the iPad calls this server |
| `MAX_GB` | `8` | The most that all notes together may take |
| `KEEP_FREE_GB` | `1` | Uploads stop when the disk has less than this left |
| `BEHIND_WORKER` | off | `1` believes the caller's address the Worker passes on. Set it once the Worker is the only way in |

The iPad only talks to an `https://` address with a real certificate, so something has to stand in front. The Worker below does. A reverse proxy of your own works as well: leave `BEHIND_WORKER` off, or have the proxy write the caller's address into `X-Notes-Address` over whatever was sent.

## Put the Worker in front

The Worker gets a free `workers.dev` address and reaches the server through a Cloudflare Tunnel and [Workers VPC](https://developers.cloudflare.com/workers-vpc/), which is in beta. No port is opened, no domain is needed, and the server has no public address.

1. In the Cloudflare dashboard, create a tunnel and run the command it shows on the server's machine. It needs `cloudflared` 2025.7.0 or later and outgoing UDP on port 7844. Give the tunnel no public hostname. Its token is a secret: keep it out of this folder.
2. Tell Workers VPC where the server is, with the tunnel's ID. It prints a service ID.

   ```sh
   cd worker
   npx wrangler vpc service create notes --type http --tunnel-id <TUNNEL_ID> --ipv4 127.0.0.1 --http-port 8080
   ```

3. Put that ID in `worker/wrangler.jsonc` in place of `<YOUR_SERVICE_ID>`, then

   ```sh
   npx wrangler deploy
   ```

   It prints the address, such as `https://notes.example.workers.dev`.
4. Add `BEHIND_WORKER=1` to `.env` and run `docker compose up -d` again. Without it, wrong codes from anywhere are all counted against one caller.

Anyone who learns the address can load the empty viewer and try codes. A code is one of 650 billion, works once and for ten minutes, and ten wrong tries stop an address for ten minutes. The same limit holds for the password below, if you set one.

## Connect an iPad or a desktop

```sh
docker compose exec notes node src/admin.ts pair
```

It prints a code. On the iPad, type the address and the code in Settings, under Server. On a desktop, open the address in Edge or Chrome, type the code, and choose Install in the address bar to have it as an app. Each device needs a code of its own.

To let any desktop in without a code, set a password:

```sh
docker compose exec -T notes node src/admin.ts password     # type it, then Enter and Ctrl+D
```

Whoever has it can read every note on the server and send PDFs to the iPad, from anywhere, so make it long and random. It never lets an iPad in, which could also write and erase. Only a salted hash of it is kept. `password --off` takes it away. Changing it or taking it away leaves the desktops that are in connected: `devices` lists them and `revoke` disconnects one.

A desktop can't change or delete a note. The one thing it can add is a PDF: choose it under Send to iPad, or drop it anywhere on the page, and pick a course. It waits here, up to 50 of them and 200 MB each, until the app is next open on an iPad, which makes a notebook of it.

The arrow at the top of an open notebook downloads it as a PDF, offline too. Its pages are the pictures the iPad sent, so for sharp ink at any size and words that can be searched, export it on the iPad.

A desktop keeps the notes and every page's picture in the browser's storage, unencrypted like any other file of yours, so connect only computers you trust. Disconnect erases that copy, and so does revoking the desktop, the next time it is online.

## Look after it

All of these start with `docker compose exec notes node src/admin.ts`:

| | |
| --- | --- |
| `password [--off]` | Let any desktop in with the password typed on standard input, or go back to codes only |
| `devices` | Who is connected and when each was last heard from |
| `revoke <device>` | Disconnect one at once, such as a lost iPad |
| `notebooks` | Every notebook, deleted ones too |
| `history <notebook>` | The revisions kept of one, or of `library` |
| `restore <notebook> [rev]` | Bring back a deleted notebook or an old revision |
| `space` | What is in use |
| `check [--drop]` | Check every file against its hash; `--drop` forgets damaged ones, and the iPad sends them again at its next sync. Desktops read their copy again too |
| `renew` | Run after putting the notes back from a copy, see below |

**What is kept.** A replaced revision and a deleted notebook stay for 30 days. When the space runs out, the oldest replaced revisions go first, never one less than a day old and never a deleted notebook. Locking a notebook in the app skips the 30 days: it is erased at once, with the library's old revisions, which can name its questions, and with files that are in no list yet.

**Encryption.** Notes are not encrypted by the server: whoever has the disk can read them. Use an encrypted disk. Behind the Worker, Cloudflare decrypts the traffic to pass it on.

**Backups.** The iPad still has everything, but if you want a copy of the volume, stop the server while it is made:

```sh
docker compose stop
docker run --rm -v server_notes:/data:ro -v "$PWD":/out alpine tar czf /out/notes-backup.tgz -C /data .
docker compose start
```

`server_notes` is the volume's name when this folder is called `server`; `docker volume ls` lists it. The archive holds the notes and the hashes of the tokens, but no token.

To put it back, on this machine or a new one, empty the volume and unpack the archive into it. Then run `renew`:

```sh
docker compose stop
docker run --rm -v server_notes:/data -v "$PWD":/in alpine sh -c 'find /data -mindepth 1 -delete && tar xzf /in/notes-backup.tgz -C /data'
docker compose start
docker compose exec notes node src/admin.ts renew
```

`renew` gives the server a new ID. The iPad then offers everything again and sends what the copy lacks, and desktops read theirs again. Without it a desktop can go on showing pages the server no longer has. A notebook you deleted for good after the copy was made is on the server again, and Restore from Server would bring it back. One you locked since is erased again at the next sync. A device paired since needs a new code.

**Updates.** Pull the new version and run `docker compose up -d --build`. An open viewer takes up its new version by itself.

**Logs.** `docker compose logs notes` shows a line for each request: the time, the kind of request, the status. Never an address, a name, a search, a token or a code.

## Send PDFs by email

`mail/` reads a Gmail mailbox and sends the PDFs in it to the iPad. A mail to `name+chem@gmail.com` goes to the course whose name is or starts with “chem”; with any other word after the +, such as `name+notes@gmail.com`, the subject can name the course. A PDF whose course isn’t clear comes in without one.

The mailbox is only opened to read, so nothing in it is marked, moved or deleted, and mail from before the first start is never looked at. Of other mail with a PDF, it reads the headers and nothing else. It only takes mail from you and from the senders you name, and only when Gmail itself vouches for the sender. The reader runs by itself: it can’t see the notes, and the notes server never has the mailbox’s password.

1. Turn on 2-Step Verification in the Google account and make an [app password](https://myaccount.google.com/apppasswords). It opens the whole mailbox to whoever has it, so a Gmail account only for this is safer than your own.
2. Put the address in `mail/mail.env`, with any other senders after it:

   ```sh
   ADDRESS=name@gmail.com
   SENDERS=me@school.example,friend@example.com
   ```

   Mail from an address under `PLAIN=`, written the same way, needs no + at all: every PDF it sends to `name@gmail.com` is taken in, and the subject names the course.

3. Run `sh mail/run.sh`, then `sh mail/password.sh`, which asks for the app password, tries it and keeps it on this machine.
4. Add `MAIL_FROM=./mail/drop` to `.env` and run `docker compose up -d`.

`docker logs notes-mail` says what was taken in and why a mail was left, without names. `sh mail/password.sh --off` stops it. Gmail takes mail of up to 25 MB, which leaves about 18 MB for a PDF, and a mail it puts in Spam isn’t seen.

## Sign the app with your own certificate

`signer/` signs each new release with an Apple certificate of your own, so an iPad can install the app without LiveContainer. It looks at GitHub every five minutes, and right away when a finished build asks for it. GitHub never gets the certificate, and nothing outside has to reach the signer.

1. On the server, put `Distribution.p12`, `Distribution.mobileprovision` and the certificate's password, as `password.txt`, in `signer/certs/`. The profile has to be an ad hoc one that lists the iPad.
2. Write `signer/signer.env`, with the repository and the address of your Worker:

   ```
   REPO=you/your-repository
   ORIGIN=https://notes.your-account.workers.dev
   BUNDLE_ID=com.example.notes
   ```

   `BUNDLE_ID` is the ID the app gets on the iPad. Leave it out for the profile's own. Set it when you sign other apps with the same profile, since an app replaces another with the same ID. Don't change it later: iPadOS takes another ID for another app, with no notebooks.
3. Run `sh signer/run.sh`, also after an update and before the next step, as it makes the folders. `docker logs ipa-signer` says what was signed, or why not.
4. Set `INSTALL_FROM=./signer/out` and `ASKED_FROM=./signer/asked` in `.env` and start the notes server again. Without compose, give it `-e INSTALL_DIR=/install -v /path/to/signer/out:/install:ro -e ASKED_DIR=/asked -v /path/to/signer/asked:/asked`.
5. To have each build signed as soon as it is out, add your Worker's address on GitHub as the secret `NOTES_SERVER`, in Settings › Secrets and variables › Actions. `signer.yml` then calls `/install/look` there after each build that passed. The call says nothing but "look now": the signer finds the release by itself, and never looks more often than every ten seconds.

Open the notes page on the iPad, in Safari, and connect it. The menu has a button that installs the app. The button's address has a key in it that changes with every build, because iPadOS fetches the app without signing in. Anyone who has that address can download the app until two builds later, but only an iPad in the profile can open it.

An app installed this way is another app than the one in LiveContainer, with its own notebooks. Connect it in its Settings › Server, and it says when there is a newer build here and has iPadOS install it. Without that, tap the button again. Never delete it first: that deletes its notebooks.

## Try it without Docker or an iPad

```sh
node src/main.ts                                       # keeps its notes in ./data
node src/admin.ts pair                                 # in another terminal
node tools/fake-ipad.ts http://127.0.0.1:8080 <code>   # add --live to watch notes arrive
node src/admin.ts pair                                 # a second code, for http://127.0.0.1:8080 in a browser
node --test
```

## The protocol

Version 1, JSON over HTTPS, `Authorization: Bearer <token>`. An error is `{"error": "<word>", "message": "<sentence>"}`.

| Request | |
| --- | --- |
| `POST /v1/pair` | A code for a token. `403 bad_code`, `429` with the seconds to wait in `Retry-After` |
| `GET /v1/hello` | The protocol, the server, its last revision, the size of a chunk, the space left. A new server ID, or a revision lower than one seen before, means that anything may be missing here |
| `POST /v1/blobs/missing` | Which files are missing and how much of each has arrived |
| `PUT /v1/blobs/<sha256>?offset=&size=` | One piece, 4 MiB at most. `409 offset` says where to go on, `422 hash` to start over |
| `GET /v1/blobs/<sha256>` | A file, whole or a `Range` of it. `404` when it isn't here, or is gone from the disk |
| `PUT /v1/notebooks/<id>/view`, `/backup`, `PUT /v1/library` | Replaces a document. Needs `If-None-Match: *` for the first and `If-Match: "<rev>"` after that. `409 missing_blobs`, `412 conflict` with the newer revision and its device, `428` without either. The same document again, from any device, answers with the revision it already has |
| `GET` of the same three | The document, with its revision as the `ETag` |
| `DELETE /v1/notebooks/<id>` | Kept for 30 days. Needs `If-Match`. With `?purge=1` erased at once, together with the library's old revisions and every file in no list. That needs no `If-Match`, and is done even when the answer is `404` because the notebook never came |
| `GET /v1/changes?since=<rev>` | What changed since, deleted notebooks among them |
| `POST /v1/inbox/take?wait=<seconds>` | The PDFs desktops sent, which are this iPad's to bring in for 15 minutes. With none there it answers when one comes, or after `wait` seconds, 25 at most. With `&sync=1` it also answers when a desktop wants the notes at once, with the ID of that in `sync` |
| `POST /v1/sync/<id>/done` | What the desktop asked for has been sent, or `{"problem": "unsaved"}`, `"failed"`, `"busy"` or `"look"` says why not all of it was |
| `POST /v1/inbox/<id>/done` | The PDF is in, as the notebook with that ID, or `{"problem": "locked"}`, `"unreadable"` or `"empty"`. `404` when the desktop took it back |

A desktop has a few requests of its own under `/viewer`, which take only its cookie and only from the server's own page. It sends a PDF with `PUT /viewer/files/<sha256>?offset=&size=`, as an iPad sends a file, then puts it in line with `POST /viewer/inbox`. `POST /viewer/sync` has the iPad save and send at once, if the app is open on it, and `sync` in `GET /viewer/changes` says how far that got.

`401` means the token was revoked or never was, `507` that there is no space, `426` another version of the protocol. The checks on each document are in [src/shape.ts](src/shape.ts). Fields the server doesn't know are kept as they came.

The viewer's own font is Fraunces, under the [SIL Open Font License](web/OFL-Fraunces.txt).
