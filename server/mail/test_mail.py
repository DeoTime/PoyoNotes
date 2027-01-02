import email
import json
import os
import tempfile
import unittest
from email.message import EmailMessage
from pathlib import Path
from unittest import mock

import mail

OWN = mail.split('sam.student@gmail.com')
SENDERS = [mail.split('sam@school.example'), OWN]
PDF = b'%PDF-1.7 a worksheet'
GOOD = 'mx.google.com; dkim=pass header.i=@school.example header.s=google header.b=ab; spf=pass (google.com: domain of sam@school.example designates 1.2.3.4 as permitted sender) smtp.mailfrom=sam@school.example; dmarc=pass (p=NONE sp=NONE dis=NONE) header.from=school.example'


def letter(to='sam.student+chem@gmail.com', sender='Sam <sam@school.example>', subject='Worksheet', results=(GOOD,), files=(('Lab 4.pdf', PDF),)):
    message = EmailMessage()
    message['From'], message['To'], message['Subject'] = sender, to, subject
    message.set_content('Here it is.')
    for name, data in files:
        message.add_attachment(data, maintype='application', subtype='pdf', filename=name)
    # As they stand in a mail, folded or not.
    before = ''.join(f'Authentication-Results: {result}\r\n' for result in results)
    return email.message_from_bytes(before.encode() + message.as_bytes())


def results(text):
    return letter(results=(text,))


class Judging(unittest.TestCase):
    def judge(self, message, is_sent=False):
        return mail.judge(message, is_sent, OWN, SENDERS)

    def test_an_approved_sender_to_a_tag_is_taken(self):
        self.assertEqual(self.judge(letter()), ('chem', None))
        self.assertEqual(self.judge(letter(to='SamStudent+Chem@googlemail.com')), ('chem', None), 'dots and capitals mean nothing')
        self.assertEqual(self.judge(letter(to='Someone <a@b.example>, "Me" <sam.student+chem-unit1@gmail.com>')), ('chem-unit1', None))

    def test_other_mail_is_left(self):
        self.assertIn('not for', self.judge(letter(to='sam.student@gmail.com'))[1])
        self.assertIn('not for', self.judge(letter(to='other+chem@gmail.com'))[1])
        self.assertIn('not for', self.judge(letter(to='sam.student+chem@elsewhere.example'))[1])
        self.assertIn('approved', self.judge(letter(sender='eve@school.example'))[1])
        self.assertIn('approved', self.judge(letter(sender='"sam@school.example" <eve@evil.example>'))[1])
        self.assertIn('approved', self.judge(letter(sender='sam@school.example, eve@evil.example'))[1])

    def test_some_senders_need_no_tag(self):
        plain = SENDERS[:1]
        judge = lambda message, is_sent=False: mail.judge(message, is_sent, OWN, SENDERS, plain)
        self.assertEqual(judge(letter(to='sam.student@gmail.com')), ('', None))
        self.assertEqual(judge(letter()), ('chem', None), 'a tag still counts')
        both = letter(to='sam.student@gmail.com, sam.student+chem@gmail.com')
        self.assertEqual(judge(both), ('chem', None))
        self.assertEqual(judge(letter(to='someone@b.example')), (None, mail.OTHER), 'mail to others')
        self.assertEqual(judge(letter(to='sam.student@gmail.com', sender='eve@evil.example')), (None, mail.OTHER))
        self.assertEqual(judge(letter(to='sam.student@gmail.com', sender='sam@school.example, eve@evil.example')), (None, mail.OTHER))
        self.assertEqual(judge(letter(to='sam.student@gmail.com', sender='sam.student@gmail.com', results=()), True), (None, mail.OTHER), 'only those that are named')
        forged = letter(to='sam.student@gmail.com', results=('mx.google.com; dmarc=fail header.from=school.example',))
        self.assertIn('can’t tell', judge(forged)[1])

    def test_mail_to_oneself_needs_no_result(self):
        mine = letter(sender='sam.student@gmail.com', results=())
        self.assertEqual(self.judge(mine, is_sent=True), ('chem', None))
        self.assertIsNone(self.judge(mine)[0], 'only when Gmail has it under Sent')
        self.assertIsNone(self.judge(letter(sender='eve@evil.example', results=()), is_sent=True)[0])

    def test_any_one_result_of_gmails_that_names_the_sender_is_enough(self):
        for text in ('mx.google.com; dmarc=pass (p=REJECT) header.from=school.example', 'mx.google.com; dkim=pass header.i=@school.example header.s=x',
                     'mx.google.com; spf=pass (google.com: ok) smtp.mailfrom=sam@school.example', 'mx.google.com;\r\n       dkim=pass header.d=school.example'):
            self.assertEqual(self.judge(results(text)), ('chem', None), text)
        quoted = 'mx.google.com;\r\n       dkim=pass header.i=@school.example header.s=x header.b="a+/b=";\r\n       arc=pass (i=1);\r\n       spf=pass (google.com: domain of "bounce+1-sam=gmail.com@mailer.example" designates 2001:db8::1 as permitted sender) smtp.mailfrom="bounce+1-sam=gmail.com@mailer.example";\r\n       dara=pass header.i=@gmail.com'
        self.assertEqual(self.judge(results(quoted)), ('chem', None))
        student = letter(sender='sam@student.school.example', results=('mx.google.com; dkim=pass header.i=@school.example',))
        self.assertTrue(mail.vouched(student, 'student.school.example'))

    def test_odd_recipients_don_t_hide_ours(self):
        for to in ('bob@b.example <bob@b.example>, sam.student+chem@gmail.com', 'sam.student+chem@gmail.com <sam.student+chem@gmail.com>', 'sam.student+chem@gmail.com,'):
            self.assertEqual(self.judge(email.message_from_string(letter().as_string().replace('To: sam.student+chem@gmail.com', f'To: {to}', 1))), ('chem', None), to)

    def test_googlemail_is_gmail(self):
        friend = letter(sender='fr.iend@googlemail.com', results=('mx.google.com; dkim=pass header.i=@googlemail.com; dmarc=pass header.from=googlemail.com',))
        self.assertEqual(mail.judge(friend, False, OWN, [mail.split('friend@gmail.com')]), ('chem', None))

    def test_a_forged_sender_is_left(self):
        for text in ('mx.google.com; dmarc=fail header.from=school.example; dkim=pass header.i=@evil.example; spf=pass smtp.mailfrom=eve@evil.example',
                     'evil.example; dmarc=pass header.from=school.example',
                     'mx.google.com.evil.example; dmarc=pass header.from=school.example',
                     'mx.google.com; spf=pass (google.com: domain of "x; dmarc=pass header.from=school.example"@evil.example) smtp.mailfrom="x; dmarc=pass header.from=school.example; "@evil.example',
                     'mx.google.com; dkim=pass header.i=@school.example(.evil.com header.s=a) header.b=abcd; dmarc=fail (p=NONE) header.from=school.example',
                     'mx.google.com; dkim=pass header.i=@school.example(.evil.com header.s=a) header.b=abcd',
                     'mx.google.com; dkim=pass header.i=@school.example; dmarc=fail (p=NONE) header.from=school.example',
                     'mx.google.com; spf=pass (google.com: domain of "x);dmarc=pass header.from=school.example ("@evil.example designates 1.2.3.4) smtp.mailfrom="x);dmarc=pass header.from=school.example ("@evil.example',
                     'mx.google.com; spf=pass (google.com: domain of x);dmarc=pass header.from=school.example (@evil.example designates 1.2.3.4) smtp.mailfrom=x@evil.example',
                     'mx.google.com; spf=pass (domain of x) smtp.mailfrom=a@b.example;dmarc=pass header.from=school.example;z=( ) smtp.mailfrom=x) smtp.mailfrom=a@b.example;dmarc=pass header.from=school.example;z=(',
                     'mx.google.com; spf=fail (x ; dmarc=pass header.from=school.example',
                     'mx.google.com; dkim=pass header.i=@example', 'mx.google.com; dkim=pass header.i=@notschool.example',
                     'mx.google.com; xdmarc=pass header.from=school.example', 'mx.google.com; dkim=fail header.i=@school.example', ''):
            self.assertIsNone(self.judge(results(text))[0], text)
        bad = 'mx.google.com; dmarc=fail header.from=school.example'
        self.assertIsNone(self.judge(letter(results=(bad, GOOD)))[0], 'the second came with the mail')
        self.assertIsNone(self.judge(letter(results=()))[0])


class Reading(unittest.TestCase):
    def test_pdfs_and_only_pdfs(self):
        message = letter(files=(('Lab 4.pdf', PDF), ('again.pdf', PDF), ('notes.pdf', b'not one'), ('dir/b\\Übung 5.PDF', PDF + b'2')))
        self.assertEqual(mail.papers(message), [('Lab 4', PDF), ('Übung 5', PDF + b'2')])

    def test_one_in_a_forwarded_mail(self):
        outer = EmailMessage()
        outer['Subject'] = 'Fwd: see this'
        outer.set_content('x')
        inner = EmailMessage()
        inner.set_content('y')
        inner.add_attachment(PDF, maintype='application', subtype='octet-stream', filename='Quiz.pdf')
        outer.add_attachment(inner)
        self.assertEqual(mail.papers(email.message_from_bytes(outer.as_bytes())), [('Quiz', PDF)])

    def test_names(self):
        raw = (b'Subject: =?utf-8?B?UmU6IEZ3ZDogw5xidW5n?=\r\nContent-Type: application/pdf\r\n\r\n' + PDF)
        self.assertEqual(mail.papers(email.message_from_bytes(raw)), [('Übung', PDF)], 'the subject when the file has no name')
        raw = b'Content-Type: application/pdf; name="=?utf-8?Q?=C3=89preuve.pdf?="\r\n\r\n' + PDF
        self.assertEqual(mail.papers(email.message_from_bytes(raw))[0][0], 'Épreuve')
        raw = b'Subject: =?nonsense?B?!!?=\r\nContent-Type: application/pdf\r\n\r\n' + PDF
        self.assertEqual(len(mail.papers(email.message_from_bytes(raw))), 1)
        raw = b'Subject: =?utf-8?B?V29ya3NoZWV0I?=\r\nContent-Type: application/pdf\r\n\r\n' + PDF
        self.assertEqual(len(mail.papers(email.message_from_bytes(raw))), 1, 'one that was cut off')


class FakeBox:
    def __init__(self, messages, following=1, validity=7):
        self.messages, self.following, self.validity, self.asked = messages, following, validity, []

    def look(self):
        return self.validity, self.following

    def search(self, first):
        return sorted(uid for uid in self.messages if uid >= first)

    def fetch(self, uid, what):
        self.asked.append((uid, what))
        message, flags = self.messages[uid] if isinstance(self.messages[uid], tuple) else (self.messages[uid], {})
        if message is None:
            return None
        return {'id': f'g{uid}', 'size': 1000, 'sent': False, 'draft': False, **flags}, message


class Rounds(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.drop = Path(folder.name, 'drop')
        self.drop.mkdir()
        self.path = Path(folder.name, 'state.json')
        self.enterContext(mock.patch.object(mail, 'say', lambda line: self.said.append(line)))
        self.said = []

    def go(self, box, state=None):
        return mail.round_of(box, state or mail.State(self.path), self.drop, OWN, SENDERS)

    def notes(self):
        return [json.loads(path.read_text()) for path in sorted(self.drop.glob('*.json'))]

    def test_old_mail_is_never_looked_at_and_new_mail_once(self):
        box = FakeBox({3: letter()}, following=4)
        self.assertEqual(self.go(box), 0)
        self.assertEqual(box.asked, [])
        box.messages[4] = letter(subject='Fwd: Acids')
        self.assertEqual(self.go(box), 1)
        note, = self.notes()
        self.assertEqual((note['name'], note['tag'], note['subject'], note['size']), ('Lab 4', 'chem', 'Acids', len(PDF)))
        paper, = self.drop.glob('*.pdf')
        self.assertEqual((paper.read_bytes(), paper.stem), (PDF, next(self.drop.glob('*.json')).stem))
        self.assertEqual(self.go(box), 0)
        self.assertEqual(box.asked, [(4, 'HEADER'), (4, '')])
        self.assertEqual(list(self.drop.glob('.*')), [])

    def test_only_the_headers_of_other_mail_are_read(self):
        box = FakeBox({1: letter(to='sam.student@gmail.com'), 2: letter(sender='eve@evil.example')})
        self.assertEqual(self.go(box), 0)
        self.assertEqual(box.asked, [(1, 'HEADER'), (2, 'HEADER')])
        self.assertEqual(len(self.said), 1, 'what isn’t for the notes isn’t mentioned')
        self.assertNotIn('@', ''.join(self.said))

    def test_one_without_a_tag_goes_by_its_subject(self):
        box = FakeBox({1: letter(to='sam.student@gmail.com', subject='Fwd: Chemistry worksheet 4')})
        self.assertEqual(mail.round_of(box, mail.State(self.path), self.drop, OWN, SENDERS, SENDERS[:1]), 1)
        note, = self.notes()
        self.assertEqual((note['tag'], note['subject']), ('', 'Chemistry worksheet 4'))

    def test_a_draft_waits_until_it_is_sent(self):
        mine = letter(sender='sam.student@gmail.com', results=())
        box, state = FakeBox({1: (mine, {'draft': True})}), mail.State(self.path)
        for _ in range(8):
            self.assertEqual(self.go(box, state), 0)
        box.messages[1] = (mine, {'sent': True})
        self.assertEqual(self.go(box, state), 1)

    def test_too_large_or_gone(self):
        self.assertEqual(self.go(FakeBox({1: (letter(), {'size': 41_000_000}), 2: None})), 0)
        self.assertEqual(mail.State(self.path).done, {1, 2})

    def test_one_that_can_t_be_read_is_left_and_holds_nothing_up(self):
        with mock.patch.object(mail, 'judge', side_effect=[KeyError('secret'), ('chem', None)]):
            self.assertEqual(self.go(FakeBox({1: letter(), 2: letter()})), 1)
        self.assertEqual(mail.State(self.path).done, {1, 2})
        self.assertNotIn('secret', ''.join(self.said))

    def test_trouble_elsewhere_never_costs_a_mail(self):
        for trouble in (OSError(28, 'No space left'), mail.imaplib.IMAP4.abort('bye')):
            box, state = FakeBox({1: letter()}), mail.State(self.path)
            with mock.patch.object(mail, 'leave', side_effect=trouble):
                for _ in range(20):
                    with self.assertRaises(type(trouble)):
                        self.go(box, state)
            self.assertEqual(state.done, set())
        self.assertEqual(self.go(box, state), 1)

    def test_one_that_gmail_won_t_hand_out_waits_a_day_while_others_go_on(self):
        class Stubborn(FakeBox):
            def fetch(self, uid, what):
                if uid == 1:
                    raise mail.imaplib.IMAP4.error('NO')
                return super().fetch(uid, what)
        box, state = Stubborn({1: letter(), 2: letter()}), mail.State(self.path)
        self.assertEqual(self.go(box, state), 1)
        self.go(box, state)
        self.assertEqual(state.done, {2})
        state.stuck[1] -= mail.PATIENCE + 1
        self.go(box, state)
        self.assertEqual(state.done, {1, 2})

    def test_many_pdfs_in_one_mail(self):
        files = [(f'{number}.pdf', PDF + bytes([number])) for number in range(25)]
        self.assertEqual(self.go(FakeBox({1: letter(files=files)})), 25)
        self.assertEqual(len(self.notes()), 25)

    def test_a_full_folder_leaves_the_rest_in_the_mailbox(self):
        for number in range(mail.MOST_WAITING):
            (self.drop / f'{number}.json').write_text('{}')
        state = mail.State(self.path)
        self.assertEqual([self.go(FakeBox({1: letter()}), state) for _ in range(3)], [0, 0, 0])
        self.assertEqual(len(self.said), 1)
        next(self.drop.glob('*.json')).unlink()
        self.assertEqual(self.go(FakeBox({1: letter()})), 1)

    def test_the_same_pdf_of_the_same_mail_has_the_same_name(self):
        self.go(FakeBox({1: letter()}))
        before = sorted(os.listdir(self.drop))
        self.path.unlink()
        self.go(FakeBox({1: letter()}))
        self.assertEqual(sorted(os.listdir(self.drop)), before)

    def test_another_mailbox_starts_afresh(self):
        self.go(FakeBox({1: letter()}))
        self.assertEqual(self.go(FakeBox({1: letter(), 2: letter()}, following=9, validity=8)), 0)
        self.assertEqual((mail.State(self.path).first, mail.State(self.path).done), (9, set()))

    def test_a_damaged_state_starts_afresh(self):
        for text in ('', '[]', '{"validity": 1}', '{"validity":1,"first":2,"done":{"a":1}}'):
            self.path.write_text(text)
            self.assertIsNone(mail.State(self.path).validity)


class FakeIMAP:
    """Answers as Gmail does, and fails on anything that could change the mailbox."""
    folders = [b'(\\HasNoChildren) "/" "INBOX"', b'(\\HasChildren \\Noselect) "/" "[Gmail]"', b'(\\All \\HasNoChildren) "/" "[Gmail]/Alle Nachrichten"']
    labels = b'"\\\\Inbox" "\\\\Sent" "Ma)ths"'

    def __init__(self, *_, **__):
        self.log = []

    def login(self, *_):
        return 'OK', [b'']

    def list(self):
        return 'OK', self.folders

    def select(self, name, readonly=False):
        assert readonly
        self.log.append(name)
        return 'OK', [b'9']

    def response(self, name):
        return name, [{'UIDVALIDITY': b'5', 'UIDNEXT': b'42'}[name]]

    def uid(self, command, *rest):
        self.log.append((command, *rest))
        if command == 'SEARCH':
            return 'OK', [b'44 41 43']
        assert command == 'FETCH' and 'PEEK' in rest[1]
        text = b'Subject: x\r\n\r\n'
        return 'OK', [(b'9 (X-GM-MSGID 1234 X-GM-LABELS (' + self.labels + b') UID 43 RFC822.SIZE 900 BODY[HEADER] {%d}' % len(text), text), b')']

    def logout(self):
        return 'BYE', []


class Gmail(unittest.TestCase):
    def box(self, **changes):
        fake = type('Fake', (FakeIMAP,), changes)
        with mock.patch.object(mail.imaplib, 'IMAP4_SSL', fake), mock.patch.object(mail, 'say'):
            return mail.Box('a@gmail.com', 'x')

    def test_it_reads_all_mail_in_any_language(self):
        box = self.box()
        self.assertEqual(box.folder, '"[Gmail]/Alle Nachrichten"')
        self.assertEqual(box.look(), (5, 42))
        self.assertEqual(self.box(folders=FakeIMAP.folders[:2]).folder, 'INBOX')

    def test_search_leaves_out_what_is_older(self):
        self.assertEqual(self.box().search(42), [43, 44])

    def test_fetch(self):
        about, headers = self.box().fetch(43, 'HEADER')
        self.assertEqual(about, {'id': '1234', 'size': 900, 'sent': True, 'draft': False})
        self.assertEqual(headers['Subject'], 'x')
        self.assertFalse(self.box(labels=b'"\\\\Inbox" "Sent" "Draft"').fetch(43, 'HEADER')[0]['sent'], 'a label of one’s own by that name')
        self.assertTrue(self.box(labels=b'\\Draft').fetch(43, 'HEADER')[0]['draft'])

    def test_a_wrong_password(self):
        def login(*_):
            raise mail.imaplib.IMAP4.error(b'[AUTHENTICATIONFAILED] Invalid credentials (Failure)')
        with self.assertRaises(mail.Refused):
            self.box(login=login)

    def test_a_passing_refusal_isn_t_the_password_s_fault(self):
        def login(*_):
            raise mail.imaplib.IMAP4.error(b'[ALERT] Too many simultaneous connections. (Failure)')
        with self.assertRaises(mail.imaplib.IMAP4.error):
            self.box(login=login)


if __name__ == '__main__':
    unittest.main()
