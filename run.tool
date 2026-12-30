#!/bin/zsh
# iPadOS 26.7.5 on the iPad Pro 2nd generation (A10X): iPad7,1 (J120), iPad7,2 (J121), iPad7,3 (J207), iPad7,4 (J208).
#
# Installs next to iPadOS 17.7.11 (a new "Xystem" volume; 17 stays recoverable unless you choose to remove it), then
# tether-boots the iPad each time you run it again. Same boot chain as the iPadOS 18 port: checkm8 + the 17.7.11 LLB
# (iBootpatch2 -RF) + pongo with the 17.7.11 sepOS (sep_racer) + palera1n's KPF, ramdisk and binpack.
#
# Everything is built on this Mac from Apple's own files (downloaded once into deps/):
#  - iPadOS 26.7.5 for the iPad Pro A12X (23H250): root, SystemOS and AppOS images (about 9.5 GB), turned into this
#    port's images by artifacts/patchset (manifest.tsv lists every change; applied with macOS's own bspatch)
#  - iPadOS 17.7.11 for this iPad: LLB, sepOS, device tree, and the model files from its root image (deleted after use)
#  - iPadOS 18.7.12 for the iPad 7: one device tree (the 18-era properties)
# Shipped pre-built: artifacts/kernelcache.im4p (tvOS 26.6.1 AppleTV6,2 kernel + this iPad's drivers), AVE.im4p (tvOS 26.6.1
# video encoder firmware), palera1n/ (palera1n's ramdisk, binpack and KPF with this port's fixes) and tools/ (sources in src/).
#
# Env: VERBOSE=1   verbose boot (kernel text instead of the Apple logo)
#      DEPS_FROM=<deps folder of the iPadOS 18 port>   on a first run, copy its shared downloads and 17 files instead
#
# Runs on macOS 12 or newer (Intel needs nothing else; Apple Silicon needs Rosetta for palera1n's tools).

set -eo pipefail

cd "${0:A:h}"
P="$PWD"

artifacts_path="$P/artifacts"
deps_path="$P/deps"
boot_base="$P/boot"

ipsw_17='https://updates.cdn-apple.com/2025SpringFCS/fullrestores/122-77166/DCA6CFE8-90E9-4B92-880D-3DE171798E40/iPad_Pro_HFR_17.7.11_21H461_Restore.ipsw'
ipsw_18='https://updates.cdn-apple.com/2026WinterFCS/97c69315-c496-45a3-9112-dca545d5188f/iPad_10.2_18.7.12_22H390_Restore.ipsw'
ipsw_26='https://updates.cdn-apple.com/2026FallFCS/f7289698-48a9-446b-83a1-0d6ee623307d/iPad_Pro_A12X_26.7.5_23H250_Restore.ipsw'
supported_17_builds=(21H461 21H472)      # iPadOS 17.7.11, 17.7.12: the iPad's own 17 install (boot pieces are always 17.7.11's)
cryptex_dir=curren6                    # same length as "current": dyld's one occurrence is rewritten in place
need_free_gb=18                        # on the iPad: root image 11 GB + cryptexes 6 GB + margin

# iPadOS 26.7.5 images (Apple's names) and the AEA keys of the two encrypted ones: what Apple's key service returns for each
# file's header (ipsw fw aea --key, 2026-12-21). aeadec checks every MAC and segment hash, so a damaged download fails.
img_root=141-99662-028.dmg
img_os=141-99664-028.dmg
img_app=141-88242-029.dmg
typeset -A aea_key=(
	$img_root 153fab85da2a24950ea4c8a29e775a29a34d5a1f88f618a3ab1561f978c9ab2b
	$img_os   3cf330a28fec92e582e88006cd9817f182bd301c9839b7c08c326f07f0004dc1
)

boot_args='wlan.factory=1'
[[ -n "$VERBOSE" ]] && boot_args="-v $boot_args"
pongo_fuse='fuse lock'
p1_flags=0x81                          # rootful (0x1) | ssv (0x80): the KPF fakefs-root redirect needs both; auto-detect misses Darwin 25
[[ -n "$VERBOSE" ]] && p1_flags=$(printf "%#x" $(( p1_flags | 0x4000000 )))   # verbose_boot: no palera1n splash over the text

rm -rf "$P/temp"
mkdir -p "$P/temp"
pushd "$P/temp" > /dev/null

# EXIT traps set inside a function run when that function returns (zsh), and local_traps then brings back this one
setopt local_traps
iproxy_pid=
function stop_iproxy { [[ -n "$iproxy_pid" ]] && kill $iproxy_pid 2> /dev/null; iproxy_pid=; true }   # only the one this script started
trap stop_iproxy EXIT

# MARK: utilities

function user_message
{
	echo "\e[35m$1\e[0m" >&2
}

function user_prompt_enter
{
	echo -n "\e[35m($1) \e[0m"
	read
}

function user_prompt_yes_no
{
	echo -n "\e[35m($1 y/n) \e[0m"
	read answer
	[[ "$answer" == y || "$answer" == Y ]]
}

function user_countdown
{
	for count in {$1..1}
	do
		user_message "$count..."
		sleep 1
	done
}

function user_dfu_helper
{
	while [[ "$(irecovery -q 2> /dev/null)" != *'MODE: DFU'* ]]
	do
		user_prompt_enter 'no dfu device found, enter for instructions'

		user_message 'get ready'
		user_countdown 3

		user_message 'hold \e[4mtop button\e[24m + \e[4mhome button\e[24m'
		user_countdown 10

		user_message 'release \e[4mtop button\e[24m, keep holding \e[4mhome button\e[24m'
		user_countdown 10
	done
}

function get_dfu_ecid
{
	irecovery -q | grep '^ECID:' | cut -d x -f 2 | sed 's/^0*//;y/abcdef/ABCDEF/'
}

function check_model
{
	local raw="$(irecovery -q | grep '^MODEL:' | awk '{print $2}')"
	case "$raw" in
		j120ap|j121ap) model="$raw"; llb_family=j120 ;;   # iPad7,1 / iPad7,2 (12.9")
		j207ap|j208ap) model="$raw"; llb_family=j207 ;;   # iPad7,3 / iPad7,4 (10.5")
		*) user_message "this script supports iPad7,1/2/3/4 (j120/j121/j207/j208) only; found '$raw'"; exit 1 ;;
	esac
	get_model_deps
}

# wait until a DFU/Recovery device answers irecovery (USB re-enumerates slowly on macOS 26)
function wait_irecovery
{
	local i
	for i in {1..60}
	do
		irecovery -q > /dev/null 2>&1 && return 0
		sleep 0.25
	done
	return 1
}

# irecovery send/command, retried while the device re-enumerates
function irec
{
	local i
	for i in {1..8}
	do
		wait_irecovery || true
		irecovery "$@" > /dev/null 2>&1 && return 0
		sleep 0.5
	done
	user_message "irecovery $* failed"
	return 1
}

# boot the SSH ramdisk from the images sshrd.sh built (each irecovery step waits for the device to come back)
function boot_sshrd_images
{
	local R="$PWD/sshramdisk"
	user_message 'pwning and booting the SSH ramdisk'
	gaster pwn > /dev/null
	gaster reset > /dev/null 2>&1 || true

	irec -f "$R/iBSS.img4"
	sleep 2
	irec -f "$R/iBEC.img4"
	irec -c go
	sleep 3

	irec -f "$R/logo.img4"
	irec -c 'setpicture 0x1'
	irec -f "$R/ramdisk.img4"
	irec -c ramdisk
	irec -f "$R/devicetree.img4"
	irec -c devicetree
	irec -f "$R/trustcache.img4"
	irec -c firmware
	irec -f "$R/kernelcache.img4"
	irec -c bootx
}

function boot_ssh_ramdisk
{
	user_dfu_helper
	check_model

	pushd SSHRD_Script > /dev/null
	# no admin password: build the ramdisk without hdiutil -copyuid / resize (as the 18 script)
	sed -i '' \
		-e 's|^\( *\)hdiutil create .*-copyuid root work/ramdisk1\.dmg$|\1:|' \
		-e 's|^\( *\)hdiutil attach -mountpoint /tmp/SSHRD work/ramdisk\.dmg -owners off$|\1hdiutil attach -nobrowse -mountpoint /tmp/SSHRD work/ramdisk.dmg -owners off|' \
		-e 's|^\( *\)hdiutil attach -mountpoint /tmp/SSHRD work/ramdisk1\.dmg -owners off$|\1cp work/ramdisk.dmg work/ramdisk1.dmg \&\& hdiutil attach -nobrowse -mountpoint /tmp/SSHRD work/ramdisk1.dmg -owners off|' \
		-e 's|^\( *\)hdiutil resize -sectors min work/ramdisk1\.dmg$|\1:|' \
		sshrd.sh
	if grep -q 'copyuid' sshrd.sh || (( $(grep -c 'cp work/ramdisk.dmg work/ramdisk1.dmg' sshrd.sh) != 1 ))
	then
		user_message 'unexpected sshrd.sh (could not switch its ramdisk build to the no-password path)'
		exit 1
	fi
	./sshrd.sh 17.7
	boot_sshrd_images
	popd > /dev/null

	sleep 15

	stop_iproxy
	if lsof -nP -iTCP:2222 -sTCP:LISTEN > /dev/null 2>&1
	then
		user_message 'port 2222 is in use on this Mac (another iproxy or SSH tunnel?): close it and run the script again'
		exit 1
	fi
	iproxy 2222 22 > /dev/null &
	iproxy_pid=$!

	sleep 5
}

function ios_ssh
{
	for retry in {1..5}
	do
		sshpass -p alpine ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p 2222 root@localhost "$@" && return

		user_message "ssh command failed ($*), retrying"
		sleep 5
	done

	user_message 'giving up'
	exit 1
}

function ios_ssh_try
{
	# one attempt, failure is an answer (for probes like `test -e`)
	sshpass -p alpine ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p 2222 root@localhost "$@"
}

function ios_scp_to
{
	local extra_args=()
	[[ "$(scp 2>&1)" == *O* ]] && extra_args=(-O)

	for retry in {1..5}
	do
		sshpass -p alpine scp -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -P 2222 $extra_args "$1" "root@localhost:$2" && return

		user_message "scp command failed ($1 -> $2), retrying"
		sleep 5
	done

	user_message 'giving up'
	exit 1
}

# one member of a remote zip (IPSW) over HTTP ranges, with SSHRD_Script's pzb: <url> <member path> <out file>
function zip_get
{
	local d="${deps_path:?}/.zip_get"
	user_message "fetching ${2:t}"
	rm -rf "${d:?}"; mkdir -p "$d"
	( cd "$d" && "$deps_path/SSHRD_Script/Darwin/pzb" -g "$2" "$1" ) || true   # (pzb shows its own progress)
	[[ -s "$d/${2:t}" ]] || { user_message "failed to fetch $2"; exit 1 }
	mv "$d/${2:t}" "$3"
	rm -rf "${d:?}"
}

function free_gb
{
	echo $(( $(df -k "$1" | awk 'NR == 2 { print $4 }') / 1024 / 1024 ))
}

# MARK: dependencies

# shared downloads (same sources and pinned versions as the 18 script), and what DEPS_FROM may provide.
# palera1n's ramdisk.dmg, binpack.dmg and checkra1n-kpf-pongo are NOT downloaded: this port's versions are in artifacts/palera1n.
shared_deps=(SSHRD_Script Pongo.bin sep_racer palera1n-macos-universal)

function check_and_get_deps
{
	if [[ $(arch) == arm64 ]] && ! arch -x86_64 true 2> /dev/null
	then
		user_message 'please install rosetta and re-run the script'
		open -b com.apple.OAHSoftwareUpdateApp
		exit 1
	fi

	# stock macOS only; everything else comes from artifacts/ or deps/
	for tool in curl unzip codesign hdiutil diskutil df shasum bspatch dd tar lsof
	do
		command -v $tool > /dev/null || { user_message "missing $tool"; exit 1 }
	done

	local f
	for f in kernelcache.im4p AVE.im4p palera1n/ramdisk.dmg palera1n/binpack.dmg palera1n/checkra1n-kpf-pongo \
	         patchset/manifest.tsv patchset/overlay.tar patchset/overlay.sha256 \
	         tools/openra1n tools/iBootpatch2 tools/pongoterm tools/aeadec tools/p2tool
	do
		[[ -s "$artifacts_path/$f" ]] || { user_message "missing input: artifacts/$f"; exit 1 }
	done
	( cd "$artifacts_path" && shasum -a 256 -c --quiet SHA256SUMS ) || { user_message 'artifacts/ does not match artifacts/SHA256SUMS (damaged or incomplete copy of this folder)'; exit 1 }
	xattr -cr "$artifacts_path/tools"
	chmod +x "$artifacts_path/tools/"*

	# our tools first, so the user's own irecovery/gaster/iproxy/sshpass/img4/palera1n/pzb are never picked
	path=("$artifacts_path/tools" "$deps_path/SSHRD_Script/Darwin" "$deps_path" $path)

	# first run with DEPS_FROM: take the 18 port's cached downloads (same files) instead of fetching them
	if [[ ! -e "$deps_path/.complete" && -n "$DEPS_FROM" ]]
	then
		[[ -e "$DEPS_FROM/.complete" ]] || { user_message "DEPS_FROM has no completed downloads: $DEPS_FROM"; exit 1 }
		user_message "copying shared downloads from $DEPS_FROM"
		mkdir -p "$deps_path"
		for f in $shared_deps
		do
			[[ -e "$DEPS_FROM/$f" ]] || { user_message "DEPS_FROM lacks $f"; exit 1 }
			cp -R "$DEPS_FROM/$f" "$deps_path/"
		done
		for f in "$DEPS_FROM"/LLB.*.im4p(N) "$DEPS_FROM"/sep-firmware.*.im4p(N) "$DEPS_FROM"/DeviceTree.*.im4p(N)
		do
			cp "$f" "$deps_path/"
		done
		[[ -e "$DEPS_FROM/17files/.complete" && ! -e "$deps_path/17files/.complete" ]] && cp -R "$DEPS_FROM/17files" "$deps_path/"
		touch "$deps_path/.complete"
	fi

	if [[ ! -e "$deps_path/.complete" ]]
	then
		user_prompt_enter 'missing shared dependencies, enter to fetch them'

		find "$deps_path" -mindepth 1 -maxdepth 1 ! -name 17files ! -name '26images*' -exec rm -rf {} + 2> /dev/null || true
		mkdir -p "$deps_path"
		pushd "$deps_path" > /dev/null

		user_message 'fetching shared dependencies'

		curl -Lf 'https://github.com/verygenericname/SSHRD_Script/archive/d99ec4a19172b87d80fd9dea25eabf39291425a0.zip' | tar xf -
		mv SSHRD_Script-* SSHRD_Script
		curl -Lf 'https://github.com/verygenericname/sshtars/archive/9f9551a14a268148d920370635e9c1bce33bf49c.zip' | tar xf -
		mv sshtars-*/* SSHRD_Script/sshtars
		rmdir sshtars-*
		chmod +x SSHRD_Script/Darwin/*
		curl -LfO 'https://nightly.link/verygenericname/gaster/workflows/makefile/main/gaster-Darwin.zip'
		unzip -o -q gaster-Darwin.zip gaster -d SSHRD_Script/Darwin
		rm gaster-Darwin.zip
		chmod +x SSHRD_Script/Darwin/gaster

		curl -LfO 'https://github.com/asdfugil/ipad6-ipados18/releases/download/2025.11.17/Pongo.bin'
		curl -LfO 'https://sep.lol/files/releases/v1.0.4/046aaa68a518c270f3050363c4ce6e0eab0129797a8a0b711f1e9f526266970c47eb4b482298d620e9b8d6546f764fd3/sep_racer'
		curl -LfO 'https://github.com/palera1n/palera1n/releases/download/v2.4/palera1n-macos-universal'
		chmod +x palera1n-macos-universal

		touch .complete
		popd > /dev/null
	fi

	chmod +x "$deps_path/SSHRD_Script/Darwin/"*

	cp -R "$deps_path/SSHRD_Script" .
	chmod -R +x SSHRD_Script
	cp "$deps_path/Pongo.bin" "$deps_path/sep_racer" .
	cp "$artifacts_path/palera1n/ramdisk.dmg" "$artifacts_path/palera1n/binpack.dmg" "$artifacts_path/palera1n/checkra1n-kpf-pongo" .
	# sep-firmware.im4p is copied by copy_sep (needs the model)

	path=("$artifacts_path/tools" "$PWD/SSHRD_Script/Darwin" "$deps_path" ${path:#$deps_path/SSHRD_Script/Darwin})

	for tool in img4 iBoot64Patcher irecovery gaster iproxy sshpass pzb
	do
		[[ "$(command -v $tool)" == "$PWD/SSHRD_Script/Darwin/$tool" ]] || { user_message "missing $tool in SSHRD_Script"; exit 1 }
	done
}

# this board's pieces of the 17 IPSW (and the iPad 7 18 tree), over HTTP ranges, each 0.1-2 MB; needs $model
function get_model_deps
{
	[[ -s "$deps_path/LLB.$llb_family.im4p"          ]] || zip_get "$ipsw_17" "Firmware/all_flash/LLB.$llb_family.RELEASE.im4p" "$deps_path/LLB.$llb_family.im4p"
	[[ -s "$deps_path/sep-firmware.$llb_family.im4p" ]] || zip_get "$ipsw_17" "Firmware/all_flash/sep-firmware.$llb_family.RELEASE.im4p" "$deps_path/sep-firmware.$llb_family.im4p"
	[[ -s "$deps_path/DeviceTree.$model.im4p"        ]] || zip_get "$ipsw_17" "Firmware/all_flash/DeviceTree.$model.im4p" "$deps_path/DeviceTree.$model.im4p"
	[[ -s "$deps_path/DeviceTree.j172ap.18.im4p"     ]] || zip_get "$ipsw_18" Firmware/all_flash/DeviceTree.j172ap.im4p "$deps_path/DeviceTree.j172ap.18.im4p"
}

# install-only inputs (booting an installed iPad needs none of these)
function check_install_deps
{
	# Apple's iPadOS 26.7.5 images (iPad Pro A12X IPSW): root + SystemOS are AEA-encrypted, AppOS is not
	local f d26="$deps_path/26images_23H250"
	if [[ ! -e "$d26/.complete" ]]
	then
		# peak use is about 17 GB (each .aea is deleted once decrypted; 14 GB stays), plus 8 GB for building the images later
		local gb=$(free_gb "$deps_path")
		(( gb >= 26 )) || { user_message "the iPadOS 26 images need about 26 GB free on this Mac; only $gb GB free"; exit 1 }
		user_prompt_enter 'missing the iPadOS 26.7.5 images (9.5 GB download, 14 GB on disk), enter to fetch them'
		rm -rf "$d26"
		mkdir -p "$d26"
		for f in $img_root $img_os
		do
			zip_get "$ipsw_26" $f.aea "$d26/$f.aea"
			user_message "decrypting $f"
			aeadec "$d26/$f.aea" "$d26/$f" "${aea_key[$f]}" || { user_message "failed to decrypt $f.aea"; exit 1 }
			rm "$d26/$f.aea"
		done
		zip_get "$ipsw_26" $img_app "$d26/$img_app"
		touch "$d26/.complete"
	fi

	# model files from the 17.7.11 root image (044-76040-038.dmg; downloaded, mounted read-only, deleted after): all J12x/J20x
	# model files + the Wi-Fi BCM4355 C0 firmware + joy configs + Wallpaper + Audio Plug-Ins + BlueTool + the Mav16 bbfw
	if [[ ! -e "$deps_path/17files/.complete" ]]
	then
		local d17="${deps_path:?}/17files"
		local out="$d17/21H461__iPad7,1_2_3_4"
		local gb=$(free_gb "$deps_path")
		(( gb >= 8 )) || { user_message "the iPadOS 17 root image needs about 8 GB free; only $gb GB free"; exit 1 }
		user_message 'fetching the iPadOS 17.7.11 root image (about 5 GB, deleted once the needed files are copied)'
		rm -rf "${d17:?}"
		mkdir -p "$out" "$d17/mnt"
		zip_get "$ipsw_17" 044-76040-038.dmg "$d17/root17.dmg"
		hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$d17/mnt" "$d17/root17.dmg" > /dev/null || { user_message 'failed to mount the iPadOS 17 root image'; exit 1 }
		trap "hdiutil detach '$d17/mnt' -quiet 2> /dev/null" EXIT
		local pat='^(.*j(120|121|207|208)[^/]*(/.*)?|System/Library/DriverExtensions/com\.apple\.DriverKit-AppleBCMWLAN\.dext/(Firmware/C-4355__s-C0/.*|PlatformConfig/iOS/joy[ab]-PlatformConfig\.plist)|Library/Wallpaper/.*|Library/Audio/Plug-Ins/.*|usr/sbin/BlueTool|usr/standalone/update/vinyl_02_Mav16\.Release\.bbfw)$'
		( cd "$d17/mnt" && find . -type f | sed 's|^\./||' | LC_ALL=C grep -E -i "$pat" ) > "$d17/list.txt" || true
		(( $(wc -l < "$d17/list.txt") > 1000 )) || { user_message "only $(wc -l < "$d17/list.txt") files matched in the iPadOS 17 root image"; exit 1 }
		tar --no-mac-metadata -cf - -C "$d17/mnt" -T "$d17/list.txt" | tar -xf - -C "$out"
		hdiutil detach "$d17/mnt" -quiet
		trap - EXIT
		rmdir "$d17/mnt"
		rm "$d17/root17.dmg" "$d17/list.txt"
		touch "$d17/.complete"
	fi

	local gb=$(free_gb "$P")
	(( gb >= 9 )) || { user_message "building the images needs about 9 GB free on this Mac; only $gb GB free"; exit 1 }
}

# MARK: install-time Mac-side prep

# 26 paths the 17 files replace wholesale (deleted on the new volume before the tar is extracted).
# Wallpaper: 26's assets are for the A12X iPads' screens; this iPad's own 17 wallpapers fit its panel.
# BlueTool: the "fix bluetooth" downgrade the iPad 6 and 18 ports use (BCM4355; 26's targets other Bluetooth chips).
replace_dirs=(Library/Wallpaper)
replace_files=(usr/sbin/BlueTool)

# This port's root.dmg, os.dmg and app.dmg from Apple's images + artifacts/patchset (manifest.tsv: one line per change).
# Each image is an APFS clone of Apple's, grown, mounted without owners (the only writable mount without admin rights), and
# every changed file is rewritten in place (Apple's inode, owner, flags and hard links stay) with bspatch. Files created here
# belong to this Mac's user; do_install gives them to root on the iPad. Every changed file is then checked against its SHA-256.
function build_images
{
	local ps="$artifacts_path/patchset" vol img mp v op p mode ow a o pl f n size dev
	typeset -A src=(root $img_root os $img_os app $img_app) grow=(root 2147483648 os 1073741824 app 67108864)
	for vol in root os app
	do
		user_message "building $vol.dmg"
		img=$vol.dmg mp="$PWD/mnt_$vol"
		rm -f $img
		cp -c "$deps_path/26images_23H250/$src[$vol]" $img
		size=$(( $(stat -f %z $img) + grow[$vol] ))
		dd if=/dev/null of=$img bs=1 seek=$size 2> /dev/null
		[[ $(stat -f %z $img) == $size ]] || { user_message "could not grow $vol.dmg"; exit 1 }
		dev=$(hdiutil attach -nomount -noverify $img 2> /dev/null | awk 'NR == 1 { print $1 }')
		[[ $dev == /dev/disk* ]] || { user_message "could not attach $vol.dmg"; exit 1 }
		diskutil apfs resizeContainer $dev 0 > /dev/null || { hdiutil detach $dev -quiet; user_message "could not resize $vol.dmg"; exit 1 }
		hdiutil detach $dev -quiet
		mkdir -p "$mp"
		hdiutil attach -nobrowse -noverify -owners off -mountpoint "$mp" $img > /dev/null 2>&1 || { user_message "could not mount $vol.dmg"; exit 1 }
		trap "hdiutil detach '$mp' -force -quiet 2> /dev/null" EXIT
		rm -f check_$vol.txt; n=0
		while IFS=$'\t' read -r v op p mode ow a o pl
		do
			[[ $v == $vol ]] || continue
			f="$mp$p"
			case $op in
			(P)	[[ -f "$f" && ! -L "$f" ]] || { user_message "$vol: $p is not a file"; exit 1 }
				bspatch "$f" patch.tmp "$ps/payload/$pl" || { user_message "$vol: bspatch failed for $p"; exit 1 }
				[[ -w "$f" ]] || chmod u+w "$f"
				cat patch.tmp > "$f"
				chmod $mode "$f";;               # a write by a non-root user clears setuid: set Apple's mode again
			(S)	[[ -f "$f" && ! -L "$f" ]] || { user_message "$vol: $p is not a file"; exit 1 }
				bspatch "$f" patch.tmp "$ps/payload/$pl" || { user_message "$vol: bspatch failed for $p"; exit 1 }
				rm -f "$f"                       # one name of a file Apple shares between bundles (hard links): only this name
				cp patch.tmp "$f"                # gets the new bytes, as its own file; the other names keep Apple's
				chmod $mode "$f";;
			(H)	;;                               # hard link of a file patched just before: already changed
			(N)	[[ -e "$f" || -L "$f" ]] && { user_message "$vol: $p already exists"; exit 1 }
				cp "$ps/payload/$pl" "$f"
				chmod $mode "$f";;
			(D)	[[ -d "$f" ]] || mkdir "$f"
				chmod $mode "$f";;
			(*)	user_message "bad patch set line: $op"; exit 1;;
			esac
			[[ $op == D ]] || print -r -- "$o  .$p" >> check_$vol.txt
			(( ++n % 500 )) || user_message "  $n changes"
		done < "$ps/manifest.tsv"
		rm -f patch.tmp
		user_message "  $n changes; checking every changed file"
		local list="$PWD/check_$vol.txt"
		( cd "$mp" && shasum -a 256 -c --quiet "$list" ) || { user_message "$vol.dmg: a changed file is not as expected"; exit 1 }
		rm -rf "$mp/.fseventsd"
		hdiutil detach "$mp" -quiet || { user_message "could not detach $vol.dmg"; exit 1 }
		trap - EXIT
		rmdir "$mp"
		rm check_$vol.txt
	done
	# created paths and split names (root:wheel on the iPad)
	awk -F'\t' '$1 == "root" && ($2 == "N" || $2 == "D" || $2 == "S") { print $3 }' "$ps/manifest.tsv" > created_paths.txt
}

function prepare_images
{
	build_images

	user_message 'preparing system_patch.tar'

	# patched dyld: cryptex1/current -> cryptex1/$cryptex_dir (the 18 port's currend scheme; keeps 17 recoverable)
	mkdir -p rootmnt stage/usr/lib stage/private/etc/rc.d
	hdiutil attach -readonly -nobrowse -noautoopen -mountpoint rootmnt root.dmg > /dev/null
	trap 'hdiutil detach rootmnt -quiet 2> /dev/null' EXIT
	cp rootmnt/usr/lib/dyld dyld.orig
	cp rootmnt/System/Library/FeatureFlags/Domain/MessageProtection.plist MessageProtection.plist
	[[ -d rootmnt/private/var/staged_system_apps ]] || { hdiutil detach rootmnt -quiet; user_message 'no staged_system_apps in the root image'; exit 1 }
	hdiutil detach rootmnt -quiet
	trap - EXIT
	rmdir rootmnt
	local n="$(LC_ALL=C grep -a -c 'cryptex1/current' dyld.orig || true)"
	[[ "$n" == 1 ]] || { user_message "expected 1 'cryptex1/current' in dyld, found $n"; exit 1 }
	(( ${#cryptex_dir} == 7 )) || { user_message "cryptex_dir must be 7 characters"; exit 1 }
	LC_ALL=C sed "s|cryptex1/current|cryptex1/$cryptex_dir|" dyld.orig > stage/usr/lib/dyld
	[[ "$(stat -f %z dyld.orig)" == "$(stat -f %z stage/usr/lib/dyld)" ]] || { user_message 'dyld size changed'; exit 1 }
	(( $(LC_ALL=C grep -a -c "cryptex1/$cryptex_dir" stage/usr/lib/dyld) == 1 )) || { user_message 'dyld patch failed'; exit 1 }
	chmod 755 stage/usr/lib/dyld
	codesign -f -s - --pagesize 4096 -i com.apple.dyld stage/usr/lib/dyld 2> /dev/null
	codesign -v stage/usr/lib/dyld || { user_message 'dyld re-sign failed'; exit 1 }
	rm dyld.orig

	# identityservicesd: with these two flags on, MessageProtection asks the SEP for Kyber keys, which the 17 sepOS can't
	# make, and identityservicesd traps. Without them it makes the keys in software.
	local ff=System/Library/FeatureFlags/Domain flag
	for flag in KyberInTheSEPRegisteredKeys KyberInTheSEPRatchetingKeys
	do
		/usr/libexec/PlistBuddy -c "Delete :$flag" MessageProtection.plist || { user_message "MessageProtection.plist: no $flag"; exit 1 }
	done
	plutil -lint -s MessageProtection.plist || { user_message 'MessageProtection.plist edit failed'; exit 1 }
	mkdir -p "stage/$ff"
	mv MessageProtection.plist "stage/$ff/"
	chmod 644 "stage/$ff/MessageProtection.plist"

	# staged_system_apps mover: palera1n's jbinit runs this once at first boot
	cat > stage/private/etc/rc.d/move_staged_apps.sh <<'EOF'
#!/cores/binpack/bin/sh
set -e
/sbin/mount -uw /
/cores/binpack/bin/rm -rf /private/var/staged_system_apps
/cores/binpack/bin/mv /staged_system_apps /private/var
/cores/binpack/bin/rm /private/etc/rc.d/move_staged_apps.sh
EOF
	chmod 755 stage/private/etc/rc.d/move_staged_apps.sh

	# root:wheel; only the new rc.d folder gets a dir entry, existing folders keep their mode/owner
	tar --no-mac-metadata --uid 0 --gid 0 --uname root --gname wheel -cf system_patch.tar -C stage ./usr/lib/dyld ./private/etc/rc.d \
		"./$ff/MessageProtection.plist"
	rm -rf stage
}

function build_rootfs
{
	user_message 'building the 17 model-files overlay tar'

	local src="$deps_path/17files/21H461__iPad7,1_2_3_4"
	[[ -d "$src" ]] || { user_message "missing $src"; exit 1 }

	# the 26 root, read-only, to see which paths it already has (cp -an semantics)
	mkdir -p rootmnt_ro
	hdiutil attach -readonly -nobrowse -noautoopen -mountpoint rootmnt_ro root.dmg > /dev/null
	trap 'hdiutil detach rootmnt_ro -quiet 2> /dev/null' EXIT

	rm -rf overlay
	mkdir -p overlay

	# copy a 17 file unless 26 has the path; replace_dirs/replace_files always win (removed on the device first).
	local in_replace p rel d
	find "$src" \( -type f -o -type l \) ! -name .DS_Store | while IFS= read -r p; do
		rel="${p#$src/}"
		in_replace=0
		for d in "${replace_dirs[@]}" "${replace_files[@]}"; do
			[[ "$rel" == "$d" || "$rel" == "$d/"* ]] && in_replace=1 && break
		done
		if (( ! in_replace )) && [[ -e "rootmnt_ro/$rel" || -L "rootmnt_ro/$rel" ]]
		then
			continue
		fi
		mkdir -p "overlay/$(dirname "$rel")"
		cp -a "$p" "overlay/$rel"
	done

	# 17 ships EventTimingProfiles for J120/J121 only, and 26 reports an error when <board>.Default.plist is missing (10.5" J207/J208).
	# Same A10X digitizer generation; the J120 and J121 files are identical, so the 10.5" gets copies of them.
	local e=System/Library/EventTimingProfiles k b
	for k in Default Pencil Touch; do for b in J207 J208; do
		[[ -e "rootmnt_ro/$e/$b.$k.plist" ]] || { mkdir -p "overlay/$e"; cp -a "$src/$e/J120.$k.plist" "overlay/$e/$b.$k.plist"; }
	done; done

	hdiutil detach rootmnt_ro -quiet
	rmdir rootmnt_ro
	trap - EXIT

	[[ -e overlay/System/Library/EventTimingProfiles/J207.Default.plist ]] || { user_message 'J207 timing profiles missing from the overlay'; exit 1 }
	[[ -e overlay/usr/sbin/BlueTool ]] || { user_message '17 BlueTool missing from the overlay'; exit 1 }

	tar --no-mac-metadata --uid 0 --gid 0 --uname root --gname wheel -cf model_overlay.tar -C overlay .
	user_message "overlay: $(find overlay \( -type f -o -type l \) | wc -l | tr -d ' ') files"
	rm -rf overlay
}

# MARK: boot an installed iPad

function boot_device
{
	while true
	do
		user_dfu_helper
		check_model

		openra1n "$PWD/Pongo.bin" || true
		sleep 5

		if [[ "$(irecovery -q 2> /dev/null)" != *'MODE: DFU'* ]]
		then
			user_message 'something went wrong with pwndfu, please retry'
			continue
		fi

		# after the LLB the iPad leaves DFU for the download mode palera1n drives: touch nothing on USB until palera1n runs
		irec -f "$persistent_path/llb.img4" || true
		break
	done

	"$deps_path/palera1n-macos-universal" -f -p -k "$PWD/Pongo.bin"

	pongoterm <<< "$pongo_fuse
/send sep_racer
modload
/send sep-firmware.im4p
sep payload
sep sep_flag 0x12
sep pwn

/send checkra1n-kpf-pongo
modload

palera1n_flags $p1_flags

/send ramdisk.dmg
ramdisk

/send binpack.dmg
overlay

xargs $boot_args

xfb
bootx" 2>&1 | while read line
	do
		echo "$line"
		if [[ "$line" == *'[Disconnected]'* ]]
		then
			killall pongoterm
		fi
	done
}

# MARK: device info (over ssh)

function find_apfs_names
{
	if ios_ssh_try test -e /dev/disk1s1
	then
		vol_prefix=/dev/disk1s
	else
		vol_prefix=/dev/disk0s1s
	fi
	physical_store=/dev/disk0s1

	# Preboot is the volume with /active (s6 on J121; probed, as in the 18 script)
	preboot_vol=
	for n in 5 6 4 3 7 9
	do
		local d="${vol_prefix}${n}"
		ios_ssh_try /sbin/mount_apfs -o ro "$d" /mnt6 > /dev/null 2>&1 || continue
		if ios_ssh_try test -e /mnt6/active
		then
			preboot_vol="$d"
			ios_ssh /sbin/umount /mnt6
			break
		fi
		ios_ssh /sbin/umount /mnt6
	done
	[[ -n "$preboot_vol" ]] || { user_message 'failed to find the Preboot volume (no /active file on any disk1sN)'; exit 1 }
}

# an earlier install of the 18 port (or of this script): p1-fakefs-rootdev names its volume
function find_previous_install
{
	old_vol=
	old_version=
	local dev="$(ios_ssh_try /usr/sbin/nvram p1-fakefs-rootdev 2> /dev/null | awk '{print $2}' || true)"
	[[ "$dev" == disk*s<->  ]] || return 0
	ios_ssh_try test -e /dev/$dev || { user_message "note: p1-fakefs-rootdev=$dev, but /dev/$dev doesn't exist (ignored)"; return 0 }
	# never one of the iPad's own volumes
	if [[ /dev/$dev == ${vol_prefix}1 || /dev/$dev == $preboot_vol ]]
	then
		user_message "p1-fakefs-rootdev points at /dev/$dev, one of the iPad's own volumes; refusing"
		exit 1
	fi
	ios_ssh_try /sbin/mount_apfs -o ro /dev/$dev /mnt8 > /dev/null 2>&1 || { user_message "note: could not mount /dev/$dev (p1-fakefs-rootdev); left alone"; return 0 }
	ios_ssh_try cat /mnt8/System/Library/CoreServices/SystemVersion.plist > old_SystemVersion.plist 2> /dev/null || true
	ios_ssh /sbin/umount /mnt8
	old_version="$(/usr/libexec/PlistBuddy -c 'Print :ProductVersion' old_SystemVersion.plist 2> /dev/null || true)"
	case "$old_version" in
		18.*|26.*) old_vol="/dev/$dev" ;;
		*) user_message "p1-fakefs-rootdev=$dev holds '$old_version', not an iPadOS 18/26 install of these ports; stopping"; exit 1 ;;
	esac
}

function get_boot_info
{
	user_message 'copying ticket'

	local found=
	for blob_disk in /dev/disk2 /dev/disk1
	do
		ios_ssh_try cat $blob_disk > blobs.bin 2> /dev/null || continue
		if img4 -i blobs.bin -m im4m > /dev/null 2>&1 && [[ -s im4m ]]
		then
			found=1
			break
		fi
	done
	[[ -n "$found" ]] || { user_message 'failed to find the onboard IM4M'; exit 1 }

	find_apfs_names

	user_message 'mounting volumes'

	ios_ssh /sbin/mount_apfs -o ro ${vol_prefix}1 /mnt1
	ios_ssh /sbin/mount_apfs -o ro "$preboot_vol" /mnt6

	ios_ssh_try cat /mnt1/System/Library/CoreServices/SystemVersion.plist > SystemVersion.plist 2> /dev/null || true
	local build="$(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' SystemVersion.plist 2> /dev/null || true)"

	preboot_folder="$(ios_ssh cat /mnt6/active)"
	[[ -n "$preboot_folder" ]] || { user_message 'failed to get preboot folder name'; exit 1 }
	local kc_dir="/mnt6/$preboot_folder/System/Library/Caches/com.apple.kernelcaches"

	if (( ! ${supported_17_builds[(Ie)$build]} ))
	then
		# iPadOS 17 removed earlier (by this script or the 18 port's): its kernel only exists as .bak, or not at all
		if [[ -z "$build" ]] && ios_ssh_try "test -e $kc_dir/kernelcache.bak -o -e $kc_dir/kernelcachd"
		then
			user_message 'note: the iPadOS 17 system volume is empty (removed after an earlier install); continuing'
		else
			user_message "the iPad must have iPadOS 17.7.11 or 17.7.12 (${(j:, :)supported_17_builds}) as its base; found '$build'"
			exit 1
		fi
	fi
	sys17_build="$build"

	if [[ $model == j121ap || $model == j208ap ]]
	then
		if ios_ssh_try test -e /mnt6/$preboot_folder/usr/local/standalone/firmware/Baseband/Mav16
		then
			user_message 'found Mav16 baseband firmware in preboot (kept as is)'
		else
			user_message 'note: no Mav16 baseband firmware folder in preboot; cellular will not work'
		fi
	fi

	user_message 'unmounting volumes'

	ios_ssh /sbin/umount /mnt1
	ios_ssh /sbin/umount /mnt6

	find_previous_install

	function swap_8_hex_bytes
	{
		echo "${1:14:2}${1:12:2}${1:10:2}${1:8:2}${1:6:2}${1:4:2}${1:2:2}${1:0:2}"
	}

	ecid="$(swap_8_hex_bytes "$(img4 -i blobs.bin -q ECID)" | sed 's/^0*//;y/abcdef/ABCDEF/')"
	[[ -n "$ecid" ]] || { user_message 'failed to get ecid'; exit 1 }

	user_message "detected $model, base ${build:-17 (removed)}, preboot $preboot_folder"
	[[ -n "$old_vol" ]] && user_message "found an earlier install: iPadOS $old_version on $old_vol"

	persistent_path="${boot_base}_$ecid"
}

# MARK: boot files (personalized with the onboard IM4M)

function copy_sep
{
	cp "$deps_path/sep-firmware.$llb_family.im4p" sep-firmware.im4p
}

function decrypt_llb_key
{
	# LLB keys for 17.7.11 / 21H461 (theapplewiki, as in the 18 script); the GID key is shared within a family:
	# j120 = iPad7,1 + iPad7,2 (12.9"), j207 = iPad7,3 + iPad7,4 (10.5")
	case "$llb_family" in
		j120) llb_key='8a2245627c3aa3cb44700a678c6df29d6945f10c3ca2af30b458e011d77fd90bdabc7b3c91e50d6dd66a8e44e57780ae' ;;
		j207) llb_key='e424ded65b7f17f49df645a413f8e96e5e9ac86e773d194cfc7bae919e132be6a8d27459337a749736c9230284356142' ;;
		*) user_message "no LLB key for family '$llb_family'"; exit 1 ;;
	esac

	img4 -i "$deps_path/LLB.$llb_family.im4p" -o .llbcheck -k "$llb_key" > /dev/null 2>&1
	grep -qa iBoot .llbcheck 2> /dev/null || { user_message "LLB key did not decrypt LLB.$llb_family.im4p"; exit 1 }
	rm -f .llbcheck
}

function build_boot_files
{
	user_message 'building boot files'

	img4 -i "$deps_path/LLB.$llb_family.im4p" -o llb_payload.bin -k "$llb_key" 2> /dev/null
	[[ -s llb_payload.bin ]] || { user_message "failed to decrypt LLB.$llb_family.im4p"; exit 1 }
	iBoot64Patcher llb_payload.bin llb2.bin
	# -RF: also skips iBoot's system-volume-auth-blob (SSV) check, so iPadOS 17 can be removed
	iBootpatch2 -RF -i llb2.bin -o llb3.bin
	# keep the LLB from direct-booting the on-disk kernel (no pongo/SEP/KPF) after a deep iPadOS 26 boot
	p2tool llbdfu llb3.bin || { user_message 'LLB: the direct-boot fallback was not found; refusing to continue'; exit 1 }

	# device tree: this board's stock 17 tree + the 18-era properties (iPad 7 18 tree) + the iPadOS 26 additions
	local dt="devicetree.$model.bin"
	img4 -i "$deps_path/DeviceTree.$model.im4p" -o dt17.bin > /dev/null 2>&1 &&
		img4 -i "$deps_path/DeviceTree.j172ap.18.im4p" -o dt172.bin > /dev/null 2>&1 &&
		[[ -s dt17.bin && -s dt172.bin ]] || { user_message 'failed to unpack the device trees'; exit 1 }
	p2tool dt dt17.bin dt172.bin dt18.bin > dt_patch.log && p2tool dt26 dt18.bin "$dt" >> dt_patch.log || { cat dt_patch.log; user_message 'device tree build failed'; exit 1 }
	[[ -s "$dt" ]] || { user_message 'device tree build failed'; exit 1 }

	mkdir -p preboot/usr/standalone/firmware/FUD preboot/System/Library/Caches/com.apple.kernelcaches
	img4 -i "$artifacts_path/kernelcache.im4p" -M im4m -o preboot/System/Library/Caches/com.apple.kernelcaches/kernelcachd
	img4 -i "$dt" -A -T dtre -M im4m -o preboot/usr/standalone/firmware/devicetred.img4
	img4 -i "$artifacts_path/AVE.im4p" -M im4m -o preboot/usr/standalone/firmware/FUD/EVA.img4
	local f
	for f in System/Library/Caches/com.apple.kernelcaches/kernelcachd usr/standalone/firmware/devicetred.img4 usr/standalone/firmware/FUD/EVA.img4
	do
		[[ -s "preboot/$f" ]] || { user_message "failed to build $f"; exit 1 }
	done
	tar --no-mac-metadata --uid 0 --gid 0 -cf preboot.tar -C preboot .

	# staged here; moved to $persistent_path only once the install is confirmed
	mkdir -p boot_new
	img4 -i llb3.bin -A -T ibss -M im4m -o boot_new/llb.img4
	cp im4m boot_new/im4m
}

# MARK: install

function remove_previous_install
{
	user_message "removing the earlier iPadOS $old_version install ($old_vol)"
	ios_ssh /sbin/apfs_deletefs "$old_vol"
	sleep 2
	ios_ssh_try test -e "$old_vol" && { user_message "$old_vol still exists after apfs_deletefs"; exit 1 }
	# (p1-fakefs-rootdev is set to the new volume further on)
}

# the fixes that are not in the images: sound (17's VirtualAudio), Touch ID, passcode, camera, graphics, app signatures, Wi-Fi
# firmware, the modem loader; plus the modem firmware link 17 has and 26 lacks
function install_overlay
{
	user_message 'adding the fixes (sound, Touch ID, passcode, camera, graphics, apps, Wi-Fi, modem)'

	local hal=/mnt8/Library/Audio/Plug-Ins/HAL/VirtualAudio.plugin fw=/usr/local/standalone/firmware
	# 17's VirtualAudio replaces 26's whole folder
	ios_ssh rm -rf $hal
	ios_scp_to "$artifacts_path/patchset/overlay.tar" /mnt8/overlay.tar
	ios_ssh /usr/bin/tar -xpf /mnt8/overlay.tar -C /mnt8 -m --no-overwrite-dir
	ios_ssh rm /mnt8/overlay.tar

	if ios_ssh_try test -d "/mnt6/$preboot_folder$fw/Baseband"
	then
		ios_ssh mkdir -p /mnt8/usr/local/standalone
		ios_ssh_try test -e /mnt8$fw -o -L /mnt8$fw && { user_message "$fw already exists on the new volume"; exit 1 }
		ios_ssh ln -s "/private/preboot/$preboot_folder$fw" /mnt8$fw
	fi
}

# remount read-only and read back what decides whether the iPad boots; nothing is switched over before this passes
function verify_install
{
	local new_dev="$1" kc=System/Library/Caches/com.apple.kernelcaches/kernelcachd bad= want got rel
	user_message 'reading everything back (a few minutes)'
	ios_ssh /bin/sync
	ios_ssh /sbin/umount /mnt8
	ios_ssh /sbin/umount /mnt6
	ios_ssh /sbin/mount_apfs -o ro "$preboot_vol" /mnt6
	ios_ssh /sbin/mount_apfs -o ro "$new_dev" /mnt8

	for rel in "$kc" usr/standalone/firmware/devicetred.img4 usr/standalone/firmware/FUD/EVA.img4
	do
		want="$(shasum -a 256 "preboot/$rel" | awk '{print $1}')"
		got="$(ios_ssh cat "/mnt6/$preboot_folder/$rel" | shasum -a 256 | awk '{print $1}')"
		[[ "$want" == "$got" ]] || { user_message "copy differs: $rel"; bad=1 }
	done
	for rel in os.dmg app.dmg
	do
		want="$(shasum -a 256 $rel | awk '{print $1}')"
		got="$(ios_ssh cat "/mnt6/cryptex1/$cryptex_dir/$rel" | shasum -a 256 | awk '{print $1}')"
		[[ "$want" == "$got" ]] || { user_message "copy differs: $rel"; bad=1 }
	done

	# system volume: the overlay files, the fixes inside the root image, the patched dyld and MessageProtection, in one tar stream
	{ cat "$artifacts_path/patchset/overlay.sha256"
	  awk -F'\t' '$1 == "root" && $8 ~ /^root\/F/ { print $7 "  " substr($3, 2) }' "$artifacts_path/patchset/manifest.tsv" } > readback.sha256
	{ cut -c67- readback.sha256; echo usr/lib/dyld; echo System/Library/FeatureFlags/Domain/MessageProtection.plist } > readback.txt
	rm -rf readback patchref; mkdir readback patchref
	# COPYFILE_DISABLE: no metadata entries (the Mac's com.apple.provenance tag on files written into the images can't be packed)
	ios_ssh "cd /mnt8 && COPYFILE_DISABLE=1 /usr/bin/tar -cf - $(tr '\n' ' ' < readback.txt)" | tar -xf - -C readback --exclude '._*'
	( cd readback && shasum -a 256 -c "$PWD/../readback.sha256" > ../readback.log 2>&1 ) || { grep -v ': OK$' readback.log || true; bad=1 }
	tar -xf system_patch.tar -C patchref
	for rel in usr/lib/dyld System/Library/FeatureFlags/Domain/MessageProtection.plist
	do
		cmp "patchref/$rel" "readback/$rel" || bad=1
	done
	[[ "$(ios_ssh ls /mnt8/Library/Audio/Plug-Ins/HAL/VirtualAudio.plugin | LC_ALL=C sort | tr '\n' ' ')" == 'Info.plist Localizable.loctable VirtualAudio _CodeSignature ' ]] || { user_message 'VirtualAudio folder is not as expected'; bad=1 }
	[[ "$(ios_ssh ls /mnt8/staged_system_apps | wc -l | tr -d ' ')" -ge 49 ]] || { user_message 'the staged apps are missing'; bad=1 }
	local owned
	owned="$(ios_ssh 'cd /mnt8 && while IFS= read -r p; do /bin/ls -ldn ".$p" || exit 1; done < /mnt8/.created_paths.txt')" || bad=1
	[[ "$(echo "$owned" | wc -l | tr -d ' ')" == "$(wc -l < created_paths.txt | tr -d ' ')" && "$(echo "$owned" | awk '$3 != 0 || $4 != 0' | wc -l | tr -d ' ')" == 0 ]] || { user_message 'created paths are not owned by root'; bad=1 }
	if [[ $model == j121ap || $model == j208ap ]]
	then
		ios_ssh_try test -L /mnt8/usr/local/standalone/firmware || user_message 'note: no modem firmware link (cellular will not work)'
	fi
	rm -rf readback patchref

	if [[ -n "$bad" ]]
	then
		user_message 'STOP: the iPad does not hold what was sent. iPadOS 17 is still the active system; do not boot 26, run the install again'
		exit 1
	fi
	user_message 'everything read back correctly'

	ios_ssh /sbin/umount /mnt8
	ios_ssh /sbin/umount /mnt6
	ios_ssh /sbin/mount_apfs "$preboot_vol" /mnt6
	ios_ssh /sbin/mount_apfs "$new_dev" /mnt8
	# (the read-back mounts read-only: the path list is removed only now)
	ios_ssh rm -f /mnt8/.created_paths.txt
}

# iPadOS 17's system volume and cryptex. Possible because the LLB skips iBoot's SSV check (iBootpatch2 -RF).
# Afterwards there is no iPadOS 17 to fall back to: a problem with 26 then needs a full restore.
function remove_17
{
	local sys17=${vol_prefix}1
	user_message "removing iPadOS 17: emptying its system volume ($sys17)"
	ios_ssh /sbin/newfs_apfs ${sys17#/dev/}
	# its cryptex images go; the tickets stay (a later install copies them from cryptex1/current)
	user_message 'removing iPadOS 17 cryptexes'
	ios_ssh "rm -f /mnt6/cryptex1/current/*.dmg"
	ios_ssh rm -f "/mnt6/$preboot_folder/System/Library/Caches/com.apple.kernelcaches/kernelcache.bak"
}

function do_install
{
	find_apfs_names

	ios_ssh /sbin/mount_apfs "$preboot_vol" /mnt6
	local kc_dir="/mnt6/$preboot_folder/System/Library/Caches/com.apple.kernelcaches"

	if [[ -n "$old_vol" ]]
	then
		remove_previous_install
		# the old cryptexes (18: currend; an earlier run of this script: $cryptex_dir)
		ios_ssh rm -rf /mnt6/cryptex1/currend "/mnt6/cryptex1/$cryptex_dir"
	fi
	ios_ssh_try test -d /mnt6/cryptex1/current || { user_message "iPadOS 17's cryptex folder (cryptex1/current) is gone: its tickets are needed; restore iPadOS 17.7.11 first"; exit 1 }

	# (no free-space check here: the SSH ramdisk has no df. The requirement is in the checklist in main.)
	ios_ssh /sbin/umount /mnt6

	user_message 'adding new system volume'

	local before="$(ios_ssh ls /dev | grep -E "^${vol_prefix#/dev/}[0-9]+$" | sort)"
	ios_ssh /sbin/newfs_apfs -A -D -o role=r -v Xystem $physical_store
	sleep 2
	local after="$(ios_ssh ls /dev | grep -E "^${vol_prefix#/dev/}[0-9]+$" | sort)"
	local new_vol="$(comm -13 <(echo "$before") <(echo "$after"))"
	if [[ $(echo "$new_vol" | wc -l) -ne 1 || -z "$new_vol" ]]
	then
		user_message "could not identify the new volume (before: $before / after: $after)"
		exit 1
	fi
	vol_num="${new_vol##*s}"
	user_message "new system volume: /dev/$new_vol"

	user_message 'mounting volumes'

	ios_ssh /sbin/mount_apfs "$preboot_vol" /mnt6
	ios_ssh /sbin/mount_apfs /dev/$new_vol /mnt8

	# 17's cryptex stays untouched (recoverable); 26's patched dyld reads cryptex1/$cryptex_dir
	user_message "preparing cryptex1/$cryptex_dir"

	ios_ssh mkdir -p "/mnt6/cryptex1/$cryptex_dir"
	ios_ssh "cp -a /mnt6/cryptex1/current/apticket.*.im4m /mnt6/cryptex1/$cryptex_dir/"
	ios_ssh "cp -a /mnt6/cryptex1/current/*.root_hash /mnt6/cryptex1/current/*.trustcache /mnt6/cryptex1/$cryptex_dir/"

	user_message 'sending root filesystem (11 GB, this is slow)'

	ios_scp_to root.dmg /mnt8/root.dmg

	ios_ssh /sbin/umount /mnt8
	ios_ssh /sbin/umount /mnt6

	user_message 'inverting system volume'

	ios_ssh /System/Library/Filesystems/apfs.fs/apfs_invert -d $physical_store -s $vol_num -n root.dmg

	ios_ssh /sbin/mount_apfs "$preboot_vol" /mnt6
	ios_ssh /sbin/mount_apfs /dev/$new_vol /mnt8

	# the paths build_images created belong to this Mac's user in the image: root:wheel, as Apple's around them
	# the list goes over as a file: the ramdisk's SSH server drops commands over ~9,000 characters, and names may hold spaces
	ios_scp_to created_paths.txt /mnt8/.created_paths.txt
	ios_ssh 'cd /mnt8 && while IFS= read -r p; do /usr/sbin/chown -h 0:0 ".$p" || exit 1; done < /mnt8/.created_paths.txt'

	user_message 'sending cryptexes (6 GB, slow)'

	ios_scp_to os.dmg "/mnt6/cryptex1/$cryptex_dir/os.dmg"
	ios_scp_to app.dmg "/mnt6/cryptex1/$cryptex_dir/app.dmg"

	user_message 'adding 17 model files'

	for dir in $replace_dirs
	do
		ios_ssh rm -rf "/mnt8/$dir"
	done

	ios_scp_to model_overlay.tar /mnt8/model_overlay.tar
	ios_scp_to system_patch.tar /mnt8/system_patch.tar
	ios_scp_to preboot.tar /mnt8/preboot.tar

	ios_ssh /usr/bin/tar -xf /mnt8/model_overlay.tar -C /mnt8 -m --no-overwrite-dir
	ios_ssh /usr/bin/tar -xf /mnt8/system_patch.tar -C /mnt8 -m --no-overwrite-dir
	ios_ssh /usr/bin/tar -xf /mnt8/preboot.tar -C /mnt6/$preboot_folder -m --no-overwrite-dir
	ios_ssh rm /mnt8/model_overlay.tar /mnt8/system_patch.tar /mnt8/preboot.tar

	install_overlay

	ios_ssh mv /mnt8/private/var/staged_system_apps /mnt8/staged_system_apps

	verify_install /dev/$new_vol

	user_message 'pointing palera1n at the new volume'

	ios_ssh /usr/sbin/nvram p1-fakefs-rootdev=disk1s$vol_num
	if ios_ssh_try test -x /usr/bin/snaputil
	then
		ios_ssh /usr/bin/snaputil -c orig-fs /mnt8
	else
		snapshot_pending=1
	fi

	if ios_ssh_try test -e $kc_dir/kernelcache
	then
		if ios_ssh_try test -e $kc_dir/kernelcache.bak
		then
			user_message 'note: both kernelcache and kernelcache.bak exist in preboot; left as they are'
		else
			user_message 'disabling iPadOS 17 (kept recoverable as kernelcache.bak)'
			ios_ssh mv $kc_dir/kernelcache $kc_dir/kernelcache.bak
		fi
	fi

	if [[ -n "$sys17_build" ]]
	then
		if user_prompt_yes_no 'remove iPadOS 17 completely? this frees about 8 GB, but any issue with iPadOS 26 will then need a full restore'
		then
			remove_17
		else
			user_message 'iPadOS 17 is left intact (it can be removed later by installing again and answering yes here)'
		fi
	fi

	user_message 'unmounting volumes'

	ios_ssh /sbin/umount /mnt6
	ios_ssh /sbin/umount /mnt8

	ios_ssh /sbin/reboot
}

# MARK: main

function main
{
	check_and_get_deps

	boot_dirs=("$boot_base"_*(N/))
	if (( $#boot_dirs )) && user_prompt_yes_no 'boot an already installed iPad?'
	then
		user_dfu_helper
		check_model
		dfu_ecid="$(get_dfu_ecid)"
		persistent_path="${boot_base}_$dfu_ecid"

		if [[ ! -e "$persistent_path/llb.img4" ]]
		then
			user_message "no boot files found for this iPad ($dfu_ecid)"
			exit 1
		fi

		copy_sep
		boot_device

		user_message 'all done!'
		exit 0
	fi

	user_message 'before proceeding, please make sure that'
	user_message '• important data is backed up'
	user_message '• the iPad has iPadOS 17.7.11 or 17.7.12 as its base, set up and activated (cellular iPads: activated with their SIM)'
	user_message '• \e[4mno passcode\e[24m and no Touch ID are set'
	user_message "• at least $need_free_gb GB is free on the iPad (Settings > General > iPad Storage on iPadOS 17; the ramdisk can't check it)"

	check_install_deps
	boot_ssh_ramdisk
	get_boot_info
	decrypt_llb_key
	prepare_images
	build_rootfs
	build_boot_files

	if [[ -n "$old_vol" ]]
	then
		user_message "this deletes the iPadOS $old_version install on $old_vol (its volume and its cryptex folder)"
	fi
	if ! user_prompt_yes_no 'ready to install. really do it?'
	then
		user_message 'the iPad has not been modified'
		ios_ssh /sbin/reboot
		exit 0
	fi

	rm -rf "$persistent_path"
	mv boot_new "$persistent_path"

	do_install

	if [[ -n "$snapshot_pending" ]]
	then
		user_message 'snaputil was not on the ramdisk: if iPadOS 26 fails, boot 17 rootless'
		user_message '(rename kernelcache.bak back), then: snaputil -c orig-fs /cores/fs/fake'
	fi

	rm -f root.dmg os.dmg app.dmg
	user_message 'all done! run the script again to boot iPadOS 26'
}

# RUN_TOOL_NO_MAIN=1 (tests): define everything, run nothing
[[ -n "$RUN_TOOL_NO_MAIN" ]] && return 0
main
