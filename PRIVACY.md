# Privacy — Desgrana

Desgrana works strictly offline.

## Update check

The only network request Desgrana makes is an optional update check, off by
default.

When enabled, it sends a single GET request, once a week, month or six months
(monthly by default), to:

    https://romaindalverny.com/desgrana/version.json

The request includes these query parameters:

| Parameter | Value                        | Example                 |
| --------- | ---------------------------- | ----------------------- |
| `os`      | Operating system             | `macos`, `windows`      |
| `osv`     | OS or distro + major version | `15`, `11`, `debian12`  |
| `arch`    | CPU architecture             | `arm64`                 |
| `v`       | Application version          | `1.7`                   |
| `l`       | System language code         | `en`                    |

It also sends a `User-Agent` header with the application version, OS name,
full OS version, CPU architecture and system language code. On Linux, the
distribution name and version come from `/etc/os-release`. Examples:

    Desgrana/1.7 (macOS; 15.2; arm64; en)
    Desgrana/1.7 (Windows; 11 build 26100; x86_64; fr)
    Desgrana/1.7 (Linux; Debian GNU/Linux 12; x86_64; de)

The purpose of these is to get an idea of the platforms usage, for future
support updates.

That is all, nothing else leaves your system.

## Turning it on or off

In Preferences, "Check for updates automatically":

| Platform | Menu                  | Default |
| -------- | --------------------- | ------- |
| macOS    | Desgrana > Settings…  | off     |
| Linux    | Edit > Preferences…   | off     |
| Windows  | Tools > Options…      | off     |

On Windows, the installer also shows this policy and offers the choice
("Check for updates" option).

## Contact

Questions: rwx@romaindalverny.com
