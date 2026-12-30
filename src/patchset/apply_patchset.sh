#!/bin/zsh
# apply_patchset.sh <patch set dir> <Apple images dir> <out dir>
# Builds root.dmg, os.dmg and app.dmg (this port's images) from Apple's iPadOS 26.6.1 iPad8,1 images and the patch set, with stock
# macOS tools only (cp, dd, hdiutil, diskutil, bspatch, shasum). The same code is in run.tool (build_images); this copy is for testing on the Mac.
# Apple images dir: 094-95433-089.dmg (root), 094-95499-091.dmg (SystemOS cryptex), 094-96441-093.dmg (AppOS cryptex), decrypted.
# Files created in the root image are owned by the Mac user (a noowners mount): run.tool sets them to root:wheel on the iPad.
set -eo pipefail
ps=${1:A} src=${2:A} out=${3:A}
[[ -f $ps/manifest.tsv && -d $src && -d $out ]] || { echo "usage: $0 <patch set> <Apple images> <out dir>"; exit 1 }
die(){ echo "STOP: $1"; [[ -n $mp ]] && hdiutil detach "$mp" -force -quiet 2>/dev/null; exit 1 }
typeset -A apple=(root 094-95433-089.dmg os 094-95499-091.dmg app 094-96441-093.dmg) grow=(root 2147483648 os 1073741824 app 67108864)
for vol in root os app; do
	echo "building $vol.dmg"
	img=$out/$vol.dmg mp=$out/mnt_$vol
	rm -f $img; cp -c ${src}/$apple[$vol](:A) $img
	size=$(( $(stat -f %z $img) + grow[$vol] ))
	dd if=/dev/null of=$img bs=1 seek=$size 2>/dev/null; [[ $(stat -f %z $img) == $size ]] || die "could not grow $vol.dmg"
	dev=$(hdiutil attach -nomount -noverify $img | awk 'NR==1{print $1}'); [[ $dev == /dev/disk* ]] || die "attach $vol.dmg"
	diskutil apfs resizeContainer $dev 0 >/dev/null || { hdiutil detach $dev -quiet; die "resize $vol.dmg"; }
	hdiutil detach $dev -quiet
	mkdir -p $mp; hdiutil attach -nobrowse -noverify -owners off -mountpoint $mp $img >/dev/null || die "mount $vol.dmg"
	tmp=$out/patch.tmp n=0
	rm -f $out/check_$vol.txt
	while IFS=$'\t' read -r v op p mode ow a o pl; do
		[[ $v == $vol ]] || continue
		f=$mp$p
		case $op in
		(P)	[[ -f $f && ! -L $f ]] || die "$vol $p is not a file"
			bspatch $f $tmp $ps/payload/$pl || die "bspatch $vol $p"
			[[ -w $f ]] || chmod u+w $f
			cat $tmp > $f; chmod $mode $f;;   # in place: Apple's inode, owner, flags and hard links stay
		(N)	[[ -e $f || -L $f ]] && die "$vol $p already exists"
			cp $ps/payload/$pl $f; chmod $mode $f;;
		(D)	[[ -d $f ]] || mkdir $f; chmod $mode $f;;
		(H)	;;   # a hard link of a file patched just before: already changed; checked below
		(*)	die "bad line $op";;
		esac
		[[ $op == D ]] || print -r -- "$o  .$p" >> $out/check_$vol.txt
		(( ++n % 500 )) || echo "  $n done"
	done < $ps/manifest.tsv
	rm -f $tmp
	echo "  $n changes; checking every changed file"
	(cd $mp && shasum -a 256 -c --quiet $out/check_$vol.txt) || die "$vol: a changed file is not as expected"
	rm -rf $mp/.fseventsd
	hdiutil detach $mp -quiet || die "detach $vol.dmg"; mp=
	rmdir $out/mnt_$vol
done
echo "ALL BUILT"
