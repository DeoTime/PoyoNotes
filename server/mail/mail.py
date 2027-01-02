"""Takes PDFs out of emails to a Gmail address's + addresses, such as name+chem@gmail.com, and leaves them for the notes server.

The mailbox is only ever opened to read: nothing in it is marked, moved or deleted. Of other mail that has a PDF, it reads the
headers and nothing else. Only approved senders count, and only when Gmail itself says that the mail is really from them. Some of
them can be let in at the plain address too.
"""
import email
import email.errors
import hashlib
import imaplib
import json
import os
import re
import ssl
import sys
import time
import uuid
from email.header import decode_header, make_header
from email.utils import getaddresses
from pathlib import Path

HOST = 'imap.gmail.com'
EVERY = 30
# Gmail's search only keeps the list short. What is found is looked at again below.
SEARCH = '"has:attachment filename:pdf -in:drafts"'
LARGEST = 40_000_000
MOST_WAITING = 50
# How long Gmail may refuse to hand out one message before it is given up.
PATIENCE = 86400
NAMES = uuid.UUID('0b9c1c52-6d0e-4b6e-9f0b-5f4f1f6f6a11')
GOOGLE = {'gmail.com', 'googlemail.com'}
OTHER = 'not for the notes'


def say(line):
    print(time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), line, flush=True)


# MARK: Who it is from and where it goes

def split(address):
    """An address as (name, tag, domain). Gmail takes no notice of dots or capitals."""
    local, _, domain = address.strip().lower().rpartition('@')
    if not local or not domain:
        return None
    if domain not in GOOGLE:
        return local, '', domain
    local, _, tag = local.partition('+')
    return local.replace('.', ''), tag, 'gmail.com'


def same(one, other):
    return one is not None and other is not None and (one[0], one[2]) == (other[0], other[2])


def tag_of(headers, own):
    """The part after the + in our own address, '' for mail to the plain one, or None when it isn't to us."""
    found = None
    for name in ('To', 'Cc', 'Bcc', 'Delivered-To'):
        for value in headers.get_all(name, []):
            # Each by itself and leniently: someone else's odd address mustn't hide ours. Who it is from is read strictly.
            for _, address in getaddresses([str(value)], strict=False):
                to = split(address)
                if same(to, own):
                    if to[1]:
                        return to[1]
                    found = ''
    return found


CLAUSES = {
    'dmarc': r'dmarc=(\w+) header\.from=(\S+)',
    'spf': r'spf=(\w+)(?: smtp\.(?:mailfrom|helo)=(\S+))',
    'dkim': r'dkim=(\w+)((?: header\.[a-z]+=\S+)*)',
}


def clauses_of(text):
    """What Gmail found, as (method, result, whom it names). None when the line isn't just as Gmail writes it.

    A sender chooses some of what stands in it, such as the address the mail came from, which could pose as a result of Gmail's own.
    """
    # Gmail puts a signature or an address in quotes when it has signs in it. These can't end a clause or a comment.
    text = re.sub(r'"([\w.+=/@-]*)"', r'\1', text)
    if re.search(r'["\\]', text):
        return None
    # Comments stand apart, hold no others and end no clause.
    text = re.sub(r'(?<=\s)\([^();]*\)(?=\s|;|$)', '', text)
    if re.search(r'[()]', text):
        return None
    first, *clauses = [' '.join(clause.split()).lower() for clause in text.split(';')]
    if first != 'mx.google.com':
        return None
    found = []
    for clause in filter(None, clauses):
        method = clause.partition('=')[0]
        if method not in CLAUSES:
            continue
        match = re.fullmatch(CLAUSES[method], clause)
        # Only a mail's signatures can be several.
        if not match or (method != 'dkim' and method in [other for other, *_ in found]):
            return None
        whom = match[2]
        if method == 'dkim':
            fields = dict(re.findall(r'header\.([a-z]+)=(\S+)', whom))
            whom = fields.get('d') or fields.get('i', '')
        whom = whom.rpartition('@')[2]
        found.append((method, match[1], 'gmail.com' if whom in GOOGLE else whom))
    return found


def vouched(headers, domain):
    """Whether Gmail found the mail to be from `domain`. Only the topmost result is Gmail's own: others came with the mail."""
    results = headers.get_all('Authentication-Results', [])
    found = clauses_of(str(results[0])) if results else None
    if not found:
        return False
    # Where the domain has a policy, that is the answer. Otherwise a signature of the domain's, or a server it names.
    for method, result, whom in found:
        if method == 'dmarc' and result != 'none':
            return result == 'pass' and whom == domain
    return any(result == 'pass' and '.' in whom and (whom == domain or (method == 'dkim' and domain.endswith('.' + whom)))
               for method, result, whom in found if method != 'dmarc')


def judge(headers, is_sent, own, senders, plain=()):
    """(tag, None) for mail to take in, or (None, why not). Senders in `plain` need no + in the address."""
    tag = tag_of(headers, own)
    if tag is None:
        return None, OTHER
    froms = [split(address) for _, address in getaddresses([str(value) for value in headers.get_all('From', [])])]
    if not tag and not (len(froms) == 1 and any(same(froms[0], sender) for sender in plain)):
        return None, OTHER
    if len(froms) != 1 or not any(same(froms[0], sender) for sender in senders):
        return None, 'the sender isn’t approved'
    # Mail to oneself never travels, so Gmail has nothing to say about it. Only the account's owner puts mail in Sent.
    if not is_sent and not vouched(headers, froms[0][2]):
        return None, 'Gmail can’t tell that it is from the sender it names'
    return tag, None


# MARK: What is in it

def readable(value):
    try:
        text = str(make_header(decode_header(str(value))))
    except (LookupError, UnicodeError, ValueError, email.errors.MessageError):
        text = str(value)
    return ' '.join(re.sub(r'[\x00-\x1f\x7f\ud800-\udfff]', ' ', text).split())


def subject_of(message):
    text = readable(message.get('Subject', ''))
    return re.sub(r'^(?:\s*(?:re|fwd?|aw|wg|tr|rv)\s*:)+\s*', '', text, flags=re.I)[:200]


def papers(message):
    """The PDFs attached to a message, and to one that is forwarded in it, each once: (name, bytes)."""
    found = {}
    for part in message.walk():
        if part.is_multipart():
            continue
        name = readable(part.get_filename() or '')
        if part.get_content_type() != 'application/pdf' and not name.lower().endswith('.pdf'):
            continue
        data = part.get_payload(decode=True) or b''
        if b'%PDF-' not in data[:1024]:
            continue
        name = re.split(r'[/\\]', name)[-1]
        name = re.sub(r'\.pdf$', '', name, flags=re.I).strip() or subject_of(message) or 'PDF'
        found.setdefault(hashlib.sha256(data).hexdigest(), (name[:80], data))
    return list(found.values())


# MARK: The mailbox

class Refused(Exception):
    """Gmail doesn't take the password."""


class Box:
    """Gmail over IMAP. EXAMINE and PEEK, so that nothing changes there."""

    def __init__(self, address, password):
        self.imap = imaplib.IMAP4_SSL(HOST, ssl_context=ssl.create_default_context(), timeout=60)
        try:
            try:
                self.imap.login(address, password)
            except imaplib.IMAP4.abort:
                raise
            except imaplib.IMAP4.error as error:
                # A passing refusal, such as too many mail apps at once. Any other is the password's fault.
                if re.search('UNAVAILABLE|simultaneous|bandwidth|System Error', str(error), re.I):
                    raise
                raise Refused from error
            self.folder = self.find()
        except BaseException:
            self.close()
            raise

    def find(self):
        """All Mail, whatever it is called in the account's language. It has what was sent to oneself, and no spam."""
        for line in self.need(self.imap.list()):
            match = re.match(rb'\((?P<flags>[^)]*)\) (?:"(?:\\.|[^"])*"|NIL) (?P<name>.+)$', line) if isinstance(line, bytes) else None
            if match and b'\\All' in match['flags'].split():
                return match['name'].decode('ascii')
        say('All Mail isn’t shown in IMAP, so only the inbox is read')
        return 'INBOX'

    @staticmethod
    def need(answer):
        kind, data = answer
        if kind != 'OK':
            raise imaplib.IMAP4.error('Gmail refused')
        return data

    def look(self):
        """Opens it afresh: (validity, the next number a message gets)."""
        self.need(self.imap.select(self.folder, readonly=True))
        number = lambda name: int(self.imap.response(name)[1][0])
        return number('UIDVALIDITY'), number('UIDNEXT')

    def search(self, first):
        data = self.need(self.imap.uid('SEARCH', 'UID', f'{first}:*', 'X-GM-RAW', SEARCH))
        # first:* has the newest message even when that is an older one.
        return sorted(uid for uid in map(int, (data[0] or b'').split()) if uid >= first)

    def fetch(self, uid, what):
        """(what Gmail says about a message, its text), or None when it is gone."""
        data = self.need(self.imap.uid('FETCH', str(uid), f'(X-GM-MSGID X-GM-LABELS RFC822.SIZE BODY.PEEK[{what}])'))
        about, text = b'', None
        for piece in data:
            if isinstance(piece, tuple):
                about += piece[0]
                if re.search(rb'BODY\[[^\]]*\] \{\d+\}$', piece[0]):
                    text = piece[1]
            elif piece:
                about += piece
        if text is None:
            return None
        has = lambda label: re.search(rb'[ (]"?\\{1,2}' + label + rb'"?[ )]', about) is not None
        return {
            'id': re.search(rb'X-GM-MSGID (\d+)', about)[1].decode(), 'size': int(re.search(rb'RFC822\.SIZE (\d+)', about)[1]),
            'sent': has(b'Sent'), 'draft': has(b'Draft'),
        }, email.message_from_bytes(text)

    def close(self):
        try:
            self.imap.logout()
        except (OSError, imaplib.IMAP4.error):
            pass


# MARK: What was done

class State:
    """Where it began and which messages are dealt with. Mail from before the first start is never looked at."""

    def __init__(self, path):
        self.path = Path(path)
        try:
            kept = json.loads(self.path.read_text())
            self.validity, self.first = int(kept['validity']), int(kept['first'])
            self.done = set(map(int, kept['done']))
        except (OSError, ValueError, KeyError, TypeError):
            self.validity, self.first, self.done = None, 0, set()
        # Since when Gmail hasn't handed out a message, and whether it was said that the folder is full.
        self.stuck, self.is_full = {}, False

    def meet(self, validity, following):
        if self.validity != validity:
            self.validity, self.first, self.done = validity, following, set()
            self.save()

    def finish(self, uid):
        self.done.add(uid)
        self.stuck.pop(uid, None)
        self.save()

    def save(self):
        put(self.path, json.dumps({'validity': self.validity, 'first': self.first, 'done': sorted(self.done)}).encode())


def put(path, data, mode=0o600):
    """In place whole or not at all."""
    fresh = path.with_name(f'.{path.name}.new')
    fresh.unlink(missing_ok=True)
    with open(os.open(fresh, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode), 'wb') as file:
        file.write(data)
        file.flush()
        os.fsync(file.fileno())
    os.chmod(fresh, mode)
    os.replace(fresh, path)


def leave(drop, mail, hints, name, data):
    """The note goes in last, so the server never finds one without its PDF. The same PDF of the same mail always has the same ID."""
    digest = hashlib.sha256(data).hexdigest()
    parcel = str(uuid.uuid5(NAMES, f'{mail} {digest}'))
    put(drop / f'{parcel}.pdf', data, 0o644)
    put(drop / f'{parcel}.json', json.dumps({'name': name, 'sha256': digest, 'size': len(data), **hints}).encode(), 0o644)


def round_of(box, state, drop, own, senders, plain=()):
    """Takes in what is new. Returns how many PDFs that was."""
    state.meet(*box.look())
    taken = 0
    for uid in box.search(state.first):
        if uid in state.done:
            continue
        # The iPad hasn't been opened for long. The rest stays in the mailbox until then.
        is_full = len(list(drop.glob('*.json'))) >= MOST_WAITING
        if is_full and not state.is_full:
            say('too many PDFs wait for the iPad, so the rest stays in the mailbox')
        state.is_full = is_full
        if is_full:
            break
        try:
            taken += take_in(box, state, uid, drop, own, senders, plain)
        except (OSError, imaplib.IMAP4.abort):
            # The network, the disk or Gmail as a whole. That says nothing about this message.
            raise
        except imaplib.IMAP4.error:
            # Gmail won't hand out this one just now. The others don't wait for it.
            if time.time() - state.stuck.setdefault(uid, time.time()) > PATIENCE:
                say('Gmail doesn’t hand out an email, so it is left')
                state.finish(uid)
        except Exception as error:
            # It would go wrong each time. The kind only: the message could quote the email.
            say(f'left an email that can’t be read: {type(error).__name__}')
            state.finish(uid)
    return taken


def take_in(box, state, uid, drop, own, senders, plain):
    found = box.fetch(uid, 'HEADER')
    if not found:
        state.finish(uid)
        return 0
    about, headers = found
    if about['draft']:
        # It may still be sent.
        return 0
    tag, problem = judge(headers, about['sent'], own, senders, plain)
    if not problem and about['size'] > LARGEST:
        problem = 'it is too large'
    if problem:
        if problem != OTHER:
            say(f'left an email: {problem}')
        state.finish(uid)
        return 0
    whole = box.fetch(uid, '')
    inside = papers(whole[1]) if whole else []
    for name, data in inside:
        leave(drop, about['id'], {'tag': tag, 'subject': subject_of(headers)}, name, data)
    state.finish(uid)
    return len(inside)


# MARK: Running

def read_password(path):
    try:
        return ''.join(Path(path).read_text().split())
    except OSError:
        return ''


def check(address, path):
    """Whether Gmail takes the password."""
    try:
        box = Box(address, read_password(path))
        box.look()
        box.close()
    except Refused:
        print('Gmail didn’t take it. Check that it is an app password for', address)
        return 1
    except (OSError, imaplib.IMAP4.error):
        print('Gmail couldn’t be reached. Try again in a moment.')
        return 1
    print('Gmail took it.')
    return 0


def main():
    address = os.environ['ADDRESS'].strip()
    own = split(address)
    listed = lambda name: [split(sender) for sender in os.environ.get(name, '').split(',') if sender.strip()]
    plain = listed('PLAIN')
    senders = [*listed('SENDERS'), *plain, own]
    if None in senders or own is None or own[2] != 'gmail.com':
        sys.exit('ADDRESS has to be a Gmail address, and SENDERS and PLAIN addresses with commas between them.')
    secret = '/secret/password'
    if sys.argv[1:2] == ['check']:
        sys.exit(check(address, sys.argv[2]))
    state, drop = State('/state/state.json'), Path('/drop')
    refused, again, wait, was = None, 0, EVERY, None
    while True:
        password = read_password(secret)
        if not password or (password == refused and time.monotonic() < again):
            if was != 'waiting':
                say('waiting for an app password')
            was = 'waiting'
            time.sleep(5)
            continue
        box = None
        try:
            box = Box(address, password)
            if was != 'connected':
                say('connected to Gmail')
            was = 'connected'
            # A fresh connection now and then, and one as soon as the password is another.
            until = time.monotonic() + 3600
            while time.monotonic() < until and read_password(secret) == password:
                taken = round_of(box, state, drop, own, senders, plain)
                if taken:
                    say(f'took in {taken} PDF{"" if taken == 1 else "s"}')
                wait = EVERY
                time.sleep(EVERY)
        except imaplib.IMAP4.abort:
            # Gmail hangs up now and then.
            time.sleep(wait)
            wait = min(wait * 2, 900)
        except Refused:
            # Asking over and over would have Gmail lock the account. Another password is tried at once.
            refused, again, was = password, time.monotonic() + 1800, 'waiting'
            say('Gmail doesn’t take the app password')
        except OSError as error:
            say(f'couldn’t go on: {type(error).__name__}')
            time.sleep(wait)
            wait = min(wait * 2, 900)
        except Exception as error:
            # The kind only: the message could quote an email.
            say(f'something went wrong: {type(error).__name__}')
            time.sleep(wait)
            wait = min(wait * 2, 900)
        finally:
            if box:
                box.close()


if __name__ == '__main__':
    main()
