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

Anyone who learns the address can load the empty viewer and try codes. A code is one of 650 billion, works once and for ten minutes, and ten wrong tries stop an address for ten minutes.

## Connect an iPad or a desktop

```sh
docker compose exec notes node src/admin.ts pair
```

It prints a code. On the iPad, type the address and the code in Settings, under Server. On a desktop, open the address in Edge or Chrome, type the code, and choose Install in the address bar to have it as an app. Each device needs a code of its own.

A desktop can only read. It keeps the notes and every page's picture in the browser's storage, unencrypted like any other file of yours, so connect only computers you trust. Disconnect erases that copy, and so does revoking the desktop, the next time it is online.

## Look after it

All of these start with `docker compose exec notes node src/admin.ts`:

| | |
| --- | --- |
| `devices` | Who is connected and when each was last heard from |
| `revoke <device>` | Disconnect one at once, such as a lost iPad |
| `notebooks` | Every notebook, deleted ones too |
| `history <notebook>` | The revisions kept of one, or of `library` |
| `restore <notebook> [rev]` | Bring back a deleted notebook or an old revision |
| `space` | What is in use |
| `check [--drop]` | Check every file against its hash; `--drop` forgets damaged ones, and the iPad sends them again |

**What is kept.** A replaced revision and a deleted notebook stay for 30 days. When the space runs out, the oldest replaced revisions go first, never one less than a day old and never a deleted notebook. Erasing a notebook from the server in the app skips the 30 days.

**Encryption.** Notes are not encrypted by the server: whoever has the disk can read them. Use an encrypted disk. Behind the Worker, Cloudflare decrypts the traffic to pass it on.

**Backups.** The iPad still has everything, but if you want a copy of the volume, stop the server while it is made:

```sh
docker compose stop
docker run --rm -v server_notes:/data:ro -v "$PWD":/out alpine tar czf /out/notes-backup.tgz -C /data .
docker compose start
```

`server_notes` is the volume's name when this folder is called `server`; `docker volume ls` lists it. The archive holds the notes and the hashes of the tokens, but no token.

**Updates.** Pull the new version and run `docker compose up -d --build`. An open viewer takes up its new version by itself.

**Logs.** `docker compose logs notes` shows a line for each request: the time, the kind of request, the status. Never an address, a name, a search, a token or a code.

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
| `POST /v1/pair` | A code for a token. `403 bad_code`, `429` |
| `GET /v1/hello` | The protocol, the server, the size of a chunk, the space left |
| `POST /v1/blobs/missing` | Which files are missing and how much of each has arrived |
| `PUT /v1/blobs/<sha256>?offset=&size=` | One piece, 4 MiB at most. `409 offset` says where to go on, `422 hash` to start over |
| `GET /v1/blobs/<sha256>` | A file, whole or a `Range` of it |
| `PUT /v1/notebooks/<id>/view`, `/backup`, `PUT /v1/library` | Replaces a document. Needs `If-None-Match: *` for the first and `If-Match: "<rev>"` after that. `409 missing_blobs`, `412 conflict` with the newer revision and its device, `428` without either |
| `GET` of the same three | The document, with its revision as the `ETag` |
| `DELETE /v1/notebooks/<id>` | Kept for 30 days. With `?purge=1` erased at once |
| `GET /v1/changes?since=<rev>` | What changed since, deleted notebooks among them |

`401` means the token was revoked or never was, `507` that there is no space, `426` another version of the protocol. The checks on each document are in [src/shape.ts](src/shape.ts). Fields the server doesn't know are kept as they came.

The viewer's own font is Fraunces, under the [SIL Open Font License](web/OFL-Fraunces.txt).
