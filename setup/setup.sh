#!/usr/bin/env bash
#
# setup.sh - Einsatzbereites Pentest-Toolbox-Setup fuer eine frische Debian-VM
#
# Ablauf: apt-Kernpakete in einem Rutsch -> pro Tool automatische Verifikation ->
# bei fehlendem apt-Paket automatischer Fallback (Kali-Paketname, pipx, gem,
# git-clone, offizieller Installer) -> was gar nicht automatisierbar ist, wird
# als Notiz am Ende ausgegeben. Script ist idempotent, kann gefahrlos erneut
# laufen (ueberspringt/aktualisiert bereits vorhandene Installationen).
#
# Aufruf: chmod +x setup.sh && ./setup.sh   (als sudo-faehiger Nutzer, NICHT als root)
#
# Abgedeckte Tools (Live-Status nach jedem Lauf in der Abschlussuebersicht):
#
#   Recon & Netzwerk:                 nmap, netcat (nc), curl, wget, dig/host (dnsutils),
#                                      smbclient, snmpwalk (snmp), ldapsearch (ldap-utils),
#                                      showmount (nfs-common), whatweb, hcxtools, redis-cli
#   Web:                              gobuster, dirb, nikto, sqlmap, httrack, dirsearch,
#                                      wpscan, Burp Suite, git-dumper, uploadserver
#   Credential-Angriffe:              hydra, john (John the Ripper), medusa
#   Exploitation & Post-Exploitation: ettercap, Metasploit Framework, Armitage,
#                                      SET (setoolkit), BeEF, impacket
#   Active Directory / Windows:       enum4linux-ng, netexec (nxc), evil-winrm
#   Forensik & Sonstiges:             exiftool, wireshark, leafpad, SecLists,
#                                      hash-identifier, PentestToolBox
#   Manuell (nicht automatisierbar):  Nessus, WLAN-Adapter-Treiber (rtl8812au)
#
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

# ===================== Basis-Helfer =====================

if [[ -t 1 ]]; then
  C_OK=$'\033[32m'; C_FAIL=$'\033[31m'; C_WARN=$'\033[33m'; C_INFO=$'\033[36m'; C_BOLD=$'\033[1m'; C_RESET=$'\033[0m'
else
  C_OK=""; C_FAIL=""; C_WARN=""; C_INFO=""; C_BOLD=""; C_RESET=""
fi

log()  { printf "%s[*]%s %s\n" "$C_INFO" "$C_RESET" "$1"; }
ok()   { printf "%s[+]%s %s\n" "$C_OK" "$C_RESET" "$1"; }
warn() { printf "%s[!]%s %s\n" "$C_WARN" "$C_RESET" "$1"; }
err()  { printf "%s[-]%s %s\n" "$C_FAIL" "$C_RESET" "$1"; }

declare -A RESULTS       # Toolname -> OK|FAIL|MANUAL
declare -A CATEGORY_OF   # Toolname -> Kategorie
ORDER=()                 # Reihenfolge fuer die Abschlussuebersicht
NOTES=()                 # Manuelle To-Dos fuer den Abschlussblock

record() { RESULTS["$2"]="$3"; CATEGORY_OF["$2"]="$1"; ORDER+=("$2"); }

check() {
  # check <Kategorie> <Anzeigename> <Pruefbefehl-als-String>
  local cat="$1" name="$2" cmd="$3"
  if eval "$cmd" >/dev/null 2>&1; then
    record "$cat" "$name" "OK"; ok "$name gefunden"
  else
    record "$cat" "$name" "FAIL"; err "$name NICHT gefunden"
  fi
}

mark_manual() {
  local cat="$1" name="$2" note="$3"
  record "$cat" "$name" "MANUAL"
  NOTES+=("$name: $note")
  warn "$name -> manuell noetig (siehe Hinweise am Ende)"
}

try_apt() {
  # try_apt pkg1 [pkg2 ...] -> installiert das erste verfuegbare Paket
  local pkg
  for pkg in "$@"; do
    if sudo apt-get install -y "$pkg" >/dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

pipx_installed() { pipx list --short 2>/dev/null | grep -q "^$1 "; }
present() { eval "$1" >/dev/null 2>&1; }   # true, wenn Pruefbefehl JETZT SCHON erfolgreich ist (Tool bereits vorhanden)

git_clone_opt() {
  # git_clone_opt <url> <zielpfad-unter-/opt>
  local url="$1" dest="$2"
  if [[ -d "$dest/.git" ]]; then
    sudo git -C "$dest" pull --ff-only --quiet >/dev/null 2>&1
  else
    sudo git clone --quiet "$url" "$dest" >/dev/null 2>&1
  fi
}

# ===================== Vorbereitung =====================

if ! sudo -v; then
  err "Kein sudo verfuegbar - bitte als sudo-faehigen Nutzer erneut ausfuehren."
  exit 1
fi
( while true; do sudo -n true; sleep 60; done ) 2>/dev/null &
SUDO_KEEPALIVE_PID=$!
trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null' EXIT

TARGET_USER="${SUDO_USER:-$USER}"

log "apt-Paketlisten aktualisieren ..."
sudo apt update
# sudo apt full-upgrade -y   # bewusst deaktiviert - kann Kernel/Treiber beeinflussen

# Debconf vorab beantworten, damit wireshark nicht interaktiv nachfragt
echo "wireshark-common wireshark-common/install-setuid boolean true" | sudo debconf-set-selections

# ===================== Kernpakete (thematisch gebatcht) =====================
# Mehrere kleinere apt-Aufrufe statt einem riesigen: schlaegt bei einem Debian-Release
# ein einzelner Paketname fehl, bricht apt-get den GESAMTEN Aufruf ab und installiert
# nichts daraus - kleinere Batches begrenzen den Schaden, ohne viel Tempo zu kosten.

log "Installiere Kern-Pakete (gebatcht) ..."
sudo apt-get install -y build-essential dkms git linux-image-amd64 linux-headers-amd64 pipx ruby ruby-dev libxml2-dev libxslt1-dev
sudo apt-get install -y nmap netcat-traditional curl wget dnsutils smbclient snmp ldap-utils nfs-common whatweb hcxtools
sudo apt-get install -y hydra sqlmap nikto gobuster dirb httrack
sudo apt-get install -y john medusa
sudo apt-get install -y libimage-exiftool-perl wireshark zaproxy

pipx ensurepath >/dev/null 2>&1
export PATH="$HOME/.local/bin:$PATH"   # pipx-Shims fuer den Rest dieses Laufs sofort nutzbar machen

sudo usermod -aG wireshark "$TARGET_USER" 2>/dev/null

# ===================== Recon & Netzwerk =====================

CAT="Recon & Netzwerk"
for entry in \
  "nmap|command -v nmap" \
  "netcat (nc)|command -v nc" \
  "curl|command -v curl" \
  "wget|command -v wget" \
  "dig/host (dnsutils)|command -v dig" \
  "smbclient|command -v smbclient" \
  "snmpwalk (snmp)|command -v snmpwalk" \
  "ldapsearch (ldap-utils)|command -v ldapsearch" \
  "showmount (nfs-common)|command -v showmount" \
  "whatweb|command -v whatweb" \
  "hcxtools|command -v hcxpcapngtool"
do
  name="${entry%%|*}"; cmd="${entry#*|}"
  check "$CAT" "$name" "$cmd"
done

# redis-tools wurde in Debian teils durch valkey-tools abgeloest
CHK="command -v redis-cli || command -v valkey-cli"
present "$CHK" || try_apt redis-tools valkey-tools >/dev/null
check "$CAT" "redis-cli" "$CHK"

# ===================== Web =====================

CAT="Web"
for entry in \
  "gobuster|command -v gobuster" \
  "dirb|command -v dirb" \
  "nikto|command -v nikto" \
  "sqlmap|command -v sqlmap"
do
  name="${entry%%|*}"; cmd="${entry#*|}"
  check "$CAT" "$name" "$cmd"
done

check "$CAT" "httrack" "command -v httrack"

CHK="command -v dirsearch || pipx_installed dirsearch"
if ! present "$CHK"; then
  if ! try_apt dirsearch; then
    log "dirsearch: kein apt-Paket, installiere per pipx ..."
    pipx install dirsearch >/dev/null 2>&1
  fi
fi
check "$CAT" "dirsearch" "$CHK"

CHK="command -v wpscan"
if ! present "$CHK"; then
  if ! try_apt wpscan; then
    log "wpscan: kein apt-Paket, installiere per gem ..."
    sudo gem install wpscan >/dev/null 2>&1
  fi
fi
if present "$CHK"; then
  check "$CAT" "wpscan" "$CHK"
else
  mark_manual "$CAT" "wpscan" "weder apt noch gem erfolgreich -> 'sudo gem install wpscan' manuell pruefen"
fi

CHK="command -v burpsuite"
present "$CHK" || try_apt burpsuite
if present "$CHK"; then
  check "$CAT" "Burp Suite" "$CHK"
else
  mark_manual "$CAT" "Burp Suite" "Community Edition manuell laden: https://portswigger.net/burp/communitydownload (.sh ausfuehrbar machen und starten)"
fi

CHK="command -v git-dumper || pipx_installed git-dumper"
present "$CHK" || pipx install git-dumper >/dev/null 2>&1
check "$CAT" "git-dumper" "$CHK"

CHK="command -v uploadserver || pipx_installed uploadserver"
present "$CHK" || pipx install uploadserver >/dev/null 2>&1
check "$CAT" "uploadserver" "$CHK"

# ===================== Credential-Angriffe =====================

CAT="Credential-Angriffe"
for entry in \
  "hydra|command -v hydra" \
  "john (John the Ripper)|command -v john" \
  "medusa|command -v medusa"
do
  name="${entry%%|*}"; cmd="${entry#*|}"
  check "$CAT" "$name" "$cmd"
done

# ===================== Exploitation & Post-Exploitation =====================

CAT="Exploitation & Post-Exploitation"

CHK="command -v ettercap"
present "$CHK" || try_apt ettercap-graphical ettercap-text-only ettercap-common
if present "$CHK"; then
  check "$CAT" "ettercap" "$CHK"
else
  mark_manual "$CAT" "ettercap" "kein passendes apt-Paket gefunden -> apt-cache search ettercap pruefen"
fi

CHK="command -v msfconsole"
if ! present "$CHK"; then
  if ! try_apt metasploit-framework; then
    log "Metasploit: kein apt-Paket, versuche offiziellen Installer ..."
    curl -fsSL -o /tmp/msfinstall "https://raw.githubusercontent.com/rapid7/metasploit-omnibus/master/config/templates/metasploit-framework-wrappers/msfupdate.erb" \
      && chmod 755 /tmp/msfinstall && sudo /tmp/msfinstall >/dev/null 2>&1
  fi
fi
if present "$CHK"; then
  check "$CAT" "Metasploit Framework" "$CHK"
else
  mark_manual "$CAT" "Metasploit Framework" "apt und Installer fehlgeschlagen -> https://docs.metasploit.com/docs/using-metasploit/getting-started/nightly-installers.html"
fi

CHK="command -v armitage"
present "$CHK" || try_apt armitage
if present "$CHK"; then
  check "$CAT" "Armitage" "$CHK"
else
  mark_manual "$CAT" "Armitage" "gilt als veraltet/unmaintained; Alternative: msfconsole direkt nutzen, sonst apt-cache search armitage pruefen"
fi

CHK="command -v setoolkit"
present "$CHK" || try_apt setoolkit set social-engineer-toolkit
if present "$CHK"; then
  check "$CAT" "SET (setoolkit)" "$CHK"
else
  mark_manual "$CAT" "SET (setoolkit)" "manuell: git clone https://github.com/trustedsec/social-engineer-toolkit.git /opt/social-engineer-toolkit && cd /opt/social-engineer-toolkit && pip3 install -r requirements.txt --break-system-packages && sudo python3 setup.py"
fi

CHK="command -v beef || command -v beef-xss"
present "$CHK" || try_apt beef-xss beef
if present "$CHK"; then
  check "$CAT" "BeEF" "$CHK"
else
  mark_manual "$CAT" "BeEF" "manuell (interaktiv, fragt DB-Passwort ab): git clone https://github.com/beefproject/beef.git /opt/beef && cd /opt/beef && ./install"
fi

CHK="command -v impacket-secretsdump || pipx_installed impacket"
present "$CHK" || pipx install impacket >/dev/null 2>&1
check "$CAT" "impacket" "$CHK"

# ===================== Active Directory / Windows =====================

CAT="Active Directory / Windows"

CHK="command -v enum4linux-ng || pipx_installed enum4linux-ng"
if ! present "$CHK"; then
  if ! try_apt enum4linux-ng; then
    log "enum4linux-ng: kein apt-Paket, installiere per pipx ..."
    pipx install enum4linux-ng >/dev/null 2>&1
  fi
fi
check "$CAT" "enum4linux-ng" "$CHK"

CHK="command -v nxc || command -v netexec || pipx_installed netexec"
present "$CHK" || pipx install netexec >/dev/null 2>&1
check "$CAT" "netexec (nxc)" "$CHK"

CHK="command -v evil-winrm"
if ! present "$CHK"; then
  if ! try_apt evil-winrm; then
    log "evil-winrm: kein apt-Paket, installiere per gem ..."
    sudo gem install evil-winrm >/dev/null 2>&1
  fi
fi
if present "$CHK"; then
  check "$CAT" "evil-winrm" "$CHK"
else
  mark_manual "$CAT" "evil-winrm" "weder apt noch gem erfolgreich -> 'sudo gem install evil-winrm' manuell pruefen"
fi

# ===================== Forensik & Sonstiges =====================

CAT="Forensik & Sonstiges"
check "$CAT" "exiftool" "command -v exiftool"
check "$CAT" "wireshark" "command -v wireshark || command -v tshark"

CHK="command -v leafpad || command -v l3afpad"
present "$CHK" || try_apt leafpad l3afpad
if present "$CHK"; then
  check "$CAT" "leafpad" "$CHK"
else
  mark_manual "$CAT" "leafpad" "kein passendes apt-Paket gefunden -> apt-cache search leafpad pruefen, alternativ mousepad/gedit"
fi

sudo mkdir -p /opt

CHK="[[ -d /usr/share/seclists ]] || [[ -d /opt/SecLists ]]"
if ! present "$CHK"; then
  if ! try_apt seclists; then
    log "SecLists: kein apt-Paket, klone nach /opt/SecLists ..."
    git_clone_opt "https://github.com/danielmiessler/SecLists.git" "/opt/SecLists"
  fi
fi
check "$CAT" "SecLists" "$CHK"

git_clone_opt "https://github.com/blackploit/hash-identifier.git" "/opt/hash-identifier"
check "$CAT" "hash-identifier" "[[ -d /opt/hash-identifier ]] || command -v hash-identifier"

git_clone_opt "https://github.com/KevGo44/PentestToolBox.git" "/opt/PentestToolBox"
check "$CAT" "PentestToolBox" "[[ -d /opt/PentestToolBox ]]"

# ===================== Immer manuell =====================

CAT="Manuell (nicht automatisierbar)"
mark_manual "$CAT" "Nessus" "Download (Login noetig): https://www.tenable.com/downloads/nessus | sudo dpkg -i Nessus-*.deb | sudo systemctl start nessusd.service | dann https://<host>:8834/"
mark_manual "$CAT" "WLAN-Adapter-Treiber (rtl8812au)" "USB-Stick anschliessen, dann: sudo git clone https://github.com/aircrack-ng/rtl8812au.git /opt/rtl8812au && cd /opt/rtl8812au && sudo make dkms_install && reboot"

# ===================== Abschlussuebersicht =====================

print_report() {
  echo
  printf "%s================== INSTALLATIONS-UEBERSICHT ==================%s\n" "$C_BOLD" "$C_RESET"
  local last_cat="" name cat status symbol color ok_count=0 total=${#ORDER[@]}
  for name in "${ORDER[@]}"; do
    cat="${CATEGORY_OF[$name]}"
    if [[ "$cat" != "$last_cat" ]]; then
      printf "\n%s-- %s --%s\n" "$C_BOLD" "$cat" "$C_RESET"
      last_cat="$cat"
    fi
    status="${RESULTS[$name]}"
    case "$status" in
      OK)     symbol="[ OK ]";   color="$C_OK";   ok_count=$((ok_count + 1)) ;;
      MANUAL) symbol="[MANU]";   color="$C_WARN" ;;
      *)      symbol="[FEHLT]";  color="$C_FAIL" ;;
    esac
    printf "  %s%s%s  %s\n" "$color" "$symbol" "$C_RESET" "$name"
  done
  echo
  printf "%s%d von %d Tools automatisch verifiziert vorhanden.%s\n" "$C_BOLD" "$ok_count" "$total" "$C_RESET"

  if ((${#NOTES[@]})); then
    echo
    printf "%sManuell zu erledigen:%s\n" "$C_WARN" "$C_RESET"
    local n
    for n in "${NOTES[@]}"; do
      printf "  - %s\n" "$n"
    done
  fi
}

print_report

echo
echo "Browser-Setup (manuell):"
echo "  Firefox-Addons: FoxyProxy, Wappalyzer"
echo "  Lesezeichen: CyberChef (https://cyberchef.org), revshells (https://www.revshells.com), crackstation (https://crackstation.net)"
echo "  Burp CA-Zertifikat importieren: http://burp (nach Proxy-Konfiguration)"

echo
echo "Setup fertig - Reboot empfohlen (Kernel-Header/Treiber)."
