"""Signs every new release of the app with one's own Apple certificate, and puts it where the notes server hands it out.

It looks at the newest release every few minutes, and at once when /asked says a build is out, so GitHub never gets the certificate. /certs has Distribution.p12, its password
in password.txt, and Distribution.mobileprovision. /out gets a folder for the app, named by a new key each time, and current.json.
"""
import datetime
import hashlib
import json
import os
import pathlib
import plistlib
import re
import secrets
import shutil
import subprocess
import tempfile
import time
import urllib.request
import zipfile

MOST = 500_000_000
KEEP_FREE = 2_000_000_000
HOUR = 3600
# Anyone can ask for a look, so this many seconds pass between two at least.
AT_LEAST = 10
# GitHub can still name the release before for a moment, so a look that was asked for and found nothing is made again after these.
AGAIN = (15, 30, 60)
# Raise it when this file signs or writes something else than before, and the build that is there is signed again.
FORMAT = 3
OWN_ID = 'dev.mathnotes.OwlLuna'
APP = 'Payload/OwlLuna.app/'


class Refused(Exception):
    """A reason that is safe to write in the log."""


def read_profile(data):
    start, end = data.find(b'<?xml'), data.find(b'</plist>')
    if start < 0 or end < 0:
        raise Refused('The profile can’t be read.')
    return plistlib.loads(data[start:end + len(b'</plist>')])


def app_id(profile):
    """The one bundle ID that the profile signs, without the team in front of it."""
    whole = profile['Entitlements']['application-identifier']
    own = whole.split('.', 1)[1]
    if '*' in own:
        return OWN_ID
    return own


def choose_bundle(profile, wanted):
    """The app's bundle ID: the one asked for, or the profile's own."""
    if wanted and not re.fullmatch(r'[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+', wanted):
        raise Refused('BUNDLE_ID isn’t a bundle ID, such as com.example.notes.')
    return wanted or app_id(profile)


def entitlements(profile, bundle):
    """Only what the app needs, however much more the profile allows.

    iPadOS holds application-identifier against the profile, so it stays the profile's whatever the app's own ID is. Apps signed with
    the same profile would share a keychain by it, so the app gets a group of its own where the profile allows one.
    """
    team, allowed = profile['TeamIdentifier'][0], profile['Entitlements'].get('keychain-access-groups', [])
    prefix, own = profile['Entitlements']['application-identifier'].split('.', 1)
    whole = f'{prefix}.{bundle}' if '*' in own else f'{prefix}.{own}'
    group = f'{prefix}.{bundle}'
    return {
        'application-identifier': whole,
        'com.apple.developer.team-identifier': team,
        'get-task-allow': False,
        'keychain-access-groups': [group if {group, f'{prefix}.*'} & set(allowed) else whole],
    }


def check_profile(profile, now):
    if profile['ExpirationDate'] <= now:
        raise Refused(f"The profile ended on {profile['ExpirationDate']:%Y-%m-%d}.")
    if not profile.get('ProvisionedDevices') or profile['Entitlements'].get('get-task-allow'):
        raise Refused('The profile isn’t an ad hoc one, which lists the iPads.')


def check_pair(profile, certificate):
    """zsign only looks at whether the certificate fits its key. An app signed with one that isn't in the profile never installs."""
    if certificate not in [bytes(each) for each in profile['DeveloperCertificates']]:
        raise Refused('The certificate isn’t the profile’s. Put both of the same kind in certs/.')


def is_due(current, build, seal, out):
    """Whether the release is newer than what is signed, or was signed with other things, or what was signed is gone."""
    if current is None or build > current.get('build', 0):
        return True
    if build < current['build']:
        return False
    return seal != current.get('seal') or not all((out / current['key'] / name).is_file() for name in ('app.ipa', 'app.plist'))


def manifest(origin, key, bundle, version):
    return plistlib.dumps({'items': [{
        'assets': [{'kind': 'software-package', 'url': f'{origin}/install/{key}/app.ipa'}],
        'metadata': {'bundle-identifier': bundle, 'bundle-version': version, 'kind': 'software', 'title': 'PoyoNotes'},
    }]})


def check_app(path, bundle, version, build, profile=None):
    with zipfile.ZipFile(path) as app:
        info = plistlib.loads(app.read(APP + 'Info.plist'))
        found = info['CFBundleIdentifier'], info['CFBundleShortVersionString'], info['CFBundleVersion']
        if found != (bundle, version, str(build)):
            raise Refused(f'The app is {found}, not {(bundle, version, str(build))}.')
        if profile is not None:
            if app.read(APP + 'embedded.mobileprovision') != profile:
                raise Refused('The signed app has another profile in it.')
            app.getinfo(APP + '_CodeSignature/CodeResources')
            app.getinfo(APP + info['CFBundleExecutable'])
        if app.testzip() is not None:
            raise Refused('The app is damaged.')


def fetch(url, most=1_000_000):
    request = urllib.request.Request(url, headers={'User-Agent': 'ipa-signer'})
    with urllib.request.urlopen(request, timeout=60) as answer:
        data = answer.read(most + 1)
    if len(data) > most:
        raise Refused('That is larger than expected.')
    return data


def run(*command):
    done = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
    if done.returncode != 0:
        raise Refused(f'{command[0]} failed: ' + ' | '.join(done.stdout.decode('utf-8', 'replace').splitlines()[-4:]))


def read_current(out):
    try:
        current = json.loads((out / 'current.json').read_text())
        return current if type(current['build']) is int and re.fullmatch('[0-9a-f]{64}', current['key']) else None
    except (OSError, ValueError, TypeError, KeyError):
        return None


def tidy(out, keep):
    for folder in out.iterdir():
        if folder.is_dir() and re.fullmatch('[0-9a-f]{64}', folder.name) and folder.name not in keep:
            shutil.rmtree(folder, ignore_errors=True)


def publish(out, signed, bundle, version, build, seal, origin, until):
    current = read_current(out)
    previous = current['key'] if current else None
    tidy(out, {previous})
    if shutil.disk_usage(out).free < signed.stat().st_size + KEEP_FREE:
        raise Refused('The disk has no room for the signed app.')
    key = secrets.token_hex(32)
    folder = out / key
    try:
        folder.mkdir(mode=0o755)
        shutil.copyfile(signed, folder / 'app.ipa')
        (folder / 'app.plist').write_bytes(manifest(origin, key, bundle, version))
        # The one before stays for one more build, for an iPad that is just asking whether to install it.
        offer = {'version': version, 'build': build, 'size': (folder / 'app.ipa').stat().st_size, 'key': key, 'bundle': bundle, 'previous': previous,
                 'until': f'{until:%Y-%m-%dT%H:%M:%SZ}', 'seal': seal}
        (out / 'current.new').write_text(json.dumps(offer))
        # In one step, so that the server finds the old one or the new one and never half of either.
        os.replace(out / 'current.new', out / 'current.json')
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    tidy(out, {key, previous})


def sign_newest(certs, out, repo, origin, wanted=''):
    release = json.loads(fetch(f'https://github.com/{repo}/releases/latest/download/update.json'))
    version, build = release['version'], release['build']
    if not isinstance(version, str) or not re.fullmatch(r'\d+\.\d+\.\d+', version) or type(build) is not int:
        raise Refused('The release says nothing usable of itself.')
    p12, profile_data = (certs / 'Distribution.p12').read_bytes(), (certs / 'Distribution.mobileprovision').read_bytes()
    profile = read_profile(profile_data)
    # Each time, so that the log says when the profile has ended and not only when the next release comes.
    check_profile(profile, datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None))
    bundle = choose_bundle(profile, wanted)
    seal = hashlib.sha256(p12 + profile_data + f'{bundle} {origin} {FORMAT}'.encode()).hexdigest()[:16]
    if not is_due(read_current(out), build, seal, out):
        return None

    listed = json.loads(fetch(f'https://api.github.com/repos/{repo}/releases/tags/v{version}'))
    digest = next(asset['digest'] for asset in listed['assets'] if asset['name'] == 'MathNotes.ipa')
    data = fetch(f'https://github.com/{repo}/releases/download/v{version}/MathNotes.ipa', MOST)
    if digest != 'sha256:' + hashlib.sha256(data).hexdigest():
        raise Refused('The download isn’t what the release lists.')

    with tempfile.TemporaryDirectory() as name:
        work = pathlib.Path(name)
        (work / 'in.ipa').write_bytes(data)
        check_app(work / 'in.ipa', OWN_ID, version, build)
        (work / 'entitlements.plist').write_bytes(plistlib.dumps(entitlements(profile, bundle)))
        # zsign takes a password only on its command line, where others on the machine could read it. This is in memory only.
        run('openssl', 'pkcs12', '-in', str(certs / 'Distribution.p12'), '-passin', f"file:{certs / 'password.txt'}", '-legacy', '-nodes', '-nocerts', '-out', str(work / 'key.pem'))
        run('openssl', 'pkcs12', '-in', str(certs / 'Distribution.p12'), '-passin', f"file:{certs / 'password.txt'}", '-legacy', '-nokeys', '-clcerts', '-out', str(work / 'cert.pem'))
        run('openssl', 'x509', '-in', str(work / 'cert.pem'), '-outform', 'DER', '-out', str(work / 'cert.der'))
        check_pair(profile, (work / 'cert.der').read_bytes())
        run('zsign', '-k', str(work / 'key.pem'), '-c', str(work / 'cert.pem'), '-m', str(certs / 'Distribution.mobileprovision'),
            '-e', str(work / 'entitlements.plist'), '-b', bundle, '-z', '6', '-t', str(work), '-o', str(work / 'out.ipa'), str(work / 'in.ipa'))
        check_app(work / 'out.ipa', bundle, version, build, profile_data)
        publish(out, work / 'out.ipa', bundle, version, build, seal, origin, profile['ExpirationDate'])
    return version, build, profile['ExpirationDate']


def read_asked(asked):
    """When someone last asked for a look, or None. Only that: what is in the file could be from anyone."""
    try:
        return os.stat(asked / 'look', follow_symlinks=False).st_mtime_ns
    except OSError:
        return None


def wait(asked, seen, pause, at_least):
    """Until the pause is over, or someone has asked since `seen` was read. Tells whether someone has."""
    start = time.monotonic()
    while (waited := time.monotonic() - start) < pause:
        if waited >= at_least and read_asked(asked) != seen:
            return True
        time.sleep(min(2, pause - waited))
    return False


def main():
    certs, out, asked = pathlib.Path('/certs'), pathlib.Path('/out'), pathlib.Path('/asked')
    repo, origin, every = os.environ['REPO'], os.environ['ORIGIN'].rstrip('/'), int(os.environ.get('EVERY', '300'))
    if not origin.startswith('https://'):
        raise SystemExit('ORIGIN has to be https, or no iPad installs from it.')
    os.umask(0o022)
    said, trouble, again = None, 0, []
    while True:
        # Read first, so that asking during a look brings another one.
        seen = read_asked(asked)
        try:
            done = sign_newest(certs, out, repo, origin, os.environ.get('BUNDLE_ID', ''))
            line, trouble = f'signed {done[0]} ({done[1]}), good until {done[2]:%Y-%m-%d}' if done else None, 0
        except Refused as reason:
            line, trouble = f'not signed: {reason}', trouble + 1
        except Exception as error:
            line, trouble = f'not signed: {type(error).__name__} {getattr(error, "code", "")}'.rstrip(), trouble + 1
        # The same trouble is said once, not every few minutes.
        if line and line != said:
            print(f'{datetime.datetime.now(datetime.timezone.utc):%Y-%m-%dT%H:%M:%SZ} {line}')
        said = line
        # Trouble that stays doesn't fetch the whole app every few minutes, nor each time someone asks.
        if trouble:
            was_asked = wait(asked, seen, max(every, min(every * 2 ** min(trouble, 10), HOUR)), every)
        elif again and not line:
            was_asked = wait(asked, seen, min(every, again.pop(0)), AT_LEAST)
        else:
            was_asked, again = wait(asked, seen, every, AT_LEAST), []
        if was_asked:
            again = list(AGAIN)


if __name__ == '__main__':
    main()
