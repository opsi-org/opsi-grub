#!/bin/bash -e

CC="\033[1;36;49m"
CN="\033[0;0;0m"

# https://www.linux.org/threads/understanding-the-various-grub-modules.11142/

# all_video:           Additional video and graphics support
# cat:                 Command "cat"
# chain:               Command "chainloader"
# configfile:          Configfile support
# echo:                Command "echo"
# efifwsetup:          Command "fwsetup" (enter UEFI firmware settings)
# efinet:              EFI based network access
# efivar_get_set:      Read write EFI vars and EFI TlsCaCertificate
# exfat:               exFAT filesystem support
# fat:                 FAT filesystem support
# font:                Font support
# gfxmenu:             Graphical menu interface
# gfxterm_background:  Background image for graphical terminal
# gfxterm:             Graphical terminal
# halt:                Command "halt"
# http:                GRUB implemented HTTP support (not needed for UEFI)
# iso9660:             Support for iso9660 filesystem
# linux:               Loader for Linux images
# linuxefi:            Loader for Linux images on EFI systems
# ls:                  Command "ls"
# memdisk:             Memdisk support
# minicmd:             Command exit to boot from a local device
# net:                 GRUB based network access
# normal:              Normal menu interface
# part_apple:          Apple partiton table support
# part_gpt:            GPT partition table support
# part_msdos:          MBR partition table support
# password:            Command "password"
# password_pbkdf2:     Password encryption
# pbkdf2:              Password encryption algorithm
# png:                 PNG support (background image)
# pxe:                 PXE support
# read:                Command "read"
# reboot:              Command "reboot"
# regexp:              Needed in grub.cfg to split mac address
# serial:              Serial console support
# sleep:               Command "sleep"
# smbios:              Read system uuid
# time:                Command "time" (print current time)
# tar:                 Needed for memdisk in tar format
# test:                Command "test"
# tftp:                GRUB implemented TFTP support (not needed for UEFI)
# true:                Provide boolean commands "true" and "false"
# video:               Support various video modes

if [ "$(uname -m)" = "x86_64" ]; then
	ARCHITECTURE="x64"
	UEFI_MODULES="efifwsetup efinet linuxefi"
	GRUB_FORMAT="x86_64-efi"
	MAKE_X86_GRUB=true
elif [ "$(uname -m)" = "aarch64" ];	then ARCHITECTURE="arm64"
	UEFI_MODULES="efifwsetup efinet linux"
	GRUB_FORMAT="arm64-efi"
	MAKE_X86_GRUB=false
else
	echo "Unsupported architecture: $(uname -m)"
	exit 1
fi
COMMON_MODULES="all_video cat chain configfile echo exfat ext2 fat font gfxmenu gfxterm_background gfxterm halt http iso9660 ls lvm memdisk minicmd msdospart normal part_apple part_gpt part_msdos password password_pbkdf2 pbkdf2 png read reboot regexp scsi search serial sleep smbios tftp time tar test true video"
LEGACY_MODULES="biosdisk gzio search_fs_file usb usb_keyboard ntfs ntfscomp"
PC_PXE_MODULES="linux net pxe"

PREFIX="/"
DST_DIR=$(realpath "grub.${ARCHITECTURE}")
DST_DIR_X86=$(realpath "grub.x86")
BASE_DIR=$(realpath $(dirname $0))
BUILD_DIR="${BASE_DIR}/build"
GRUB_VERSION=$(opsi-dev-cli project info version | cut -d- -f1)

cd $BASE_DIR

verbose=false
update_patches=false
while [ "$1" != "" ]; do
	case $1 in
		--update-patches)
			update_patches=true
			;;
		-v|--verbose)
			verbose=true
			;;
		*)
			echo "Unknown option: $1"
			exit 1
	esac
	shift
done

if [ "$EUID" -eq 0 ]; then
	apt-get --yes install \
		build-essential automake autopoint pkg-config flex bison xfonts-unifont gettext libc6-dev \
		dosfstools mtools libfreetype6-dev libdevmapper-dev libfuse-dev liblzma-dev \
		libefiboot-dev libefivar-dev git wget python3 rpm2cpio cpio
fi

function prepare_source() {
	cd $BASE_DIR

	rm -rf $BUILD_DIR
	mkdir -p $BUILD_DIR

	opsi-dev-cli -l6 binary pull
	cd $BUILD_DIR
	tar -xvf grub2_$GRUB_VERSION.orig.tar.xz

	rm -f ../patch-series
	mkdir suse_patches
	cd suse_patches
	rpm2cpio ../grub2-${GRUB_VERSION}-*.src.rpm | cpio -idmv
	cat grub2.spec | grep '^Patch' | awk '{ print "suse_patches/"$2 }' >> ../../patch-series
	cd ..
	cat ../opsi-patch-series >> ../patch-series
	ln -s ../opsi_patches .

	cd "grub-$GRUB_VERSION"
	cp docs/grub.texi docs/grub2.texi
}

function apply_patches() {
	skip_match="$1"
	src="${BUILD_DIR}/grub-$GRUB_VERSION"
	orig="${src}.orig"
	run_diff=false
	cd $src
	while read -r patch_file; do
		[[ "${patch_file}" == "" ]] && continue
		[[ ${patch_file} == \#* ]] && continue
		if ${update_patches} && [[ "${patch_file}" == "opsi_patches/"* ]]; then
			rm -rf "${orig}"
			cp -a "${src}" "${orig}"
			run_diff=true
		fi
		[[ -n ${skip_match} && ${patch_file} == *${skip_match}* ]] && continue
		echo -e "${CC}Apply patch: ${patch_file}${CN}"
		patch_options="-p1"
		$run_diff && patch_options="${patch_options} --no-backup-if-mismatch"
		patch $patch_options < ../${patch_file}
		if $run_diff; then
			echo -e "${CC}Updating patch file: ${patch_file}${CN}"
			cd $BUILD_DIR
			diff -urN $(basename "$orig") $(basename "$src") > $patch_file || true
			cd $src
			rm -rf "${orig}"
		fi
	done < ../../patch-series
	cp docs/grub.texi docs/grub2.texi
	# sed -i -E "s/^AC_INIT\\(\\[GRUB\\].*/AC_INIT([GRUB],[${VERSION}],[bug-grub@gnu.org])/" grub-2.06/configure.ac
}

function make_image() {
	cd "${BASE_DIR}/build/grub-$GRUB_VERSION"

	format="$1"
	debug="$2"
	pxe="$3"
	mkimage_extra_params=""
	$verbose && mkimage_extra_params="--verbose"

	echo -e "${CC}=== Building GRUB image (${format}${pxe}${debug}) ===========================${CN}"

	rm -rf memdisk
	cp -a ../../memdisk .
	mkdir -p memdisk/boot/grub
	cp ../../grub${debug}.cfg memdisk/boot/grub/grub.cfg
	mkdir -p memdisk/boot/grub/fonts
	# unicode.pf2 is too large
	cp euro.pf2 memdisk/boot/grub/fonts/euro.pf2
	memdisk_args=$(for file in $(find memdisk -type f); do echo "${file/memdisk\///}=${file}"; done | xargs)
	# --modules are built into the image
	# --install-modules are installed into memdisk
	if [ "$format" = "i386-pc" ]; then
		./grub-mkstandalone \
			--output="${DST_DIR_X86}/grub${pxe}${debug}.x86.bios" \
			--format=${format}${pxe} \
			--directory=./grub-core \
			--modules="$COMMON_MODULES $LEGACY_MODULES $PC_PXE_MODULES" \
			--install-modules="" \
			--locales="" \
			$mkimage_extra_params \
			$memdisk_args
	else
		./grub-mkstandalone \
			--output="${DST_DIR}/grub${debug}.$ARCHITECTURE.efi" \
			--format="${format}" \
			--directory=./grub-core \
			--modules="$COMMON_MODULES $UEFI_MODULES" \
			--install-modules="" \
			--locales="" \
			--sbat="sbat.csv" \
			$mkimage_extra_params \
			$memdisk_args
	fi
}

function build() {
	cd "${BASE_DIR}/build/grub-$GRUB_VERSION"

	[ -d $DST_DIR ] || mkdir -p $DST_DIR

	cp ../../sbat.csv sbat.csv

	if [ ! -e autogen.marker ]; then
		./autogen.sh
		date > autogen.marker
	fi


	make_extra_params=""
	$verbose || make_extra_params="--quiet"
	$verbose  && set -x

	if $MAKE_X86_GRUB; then
		mkdir -p "${DST_DIR_X86}"
		echo -e "${CC}=== Building GRUB for x86 BIOS ===========================${CN}"
		make distclean || true
		./configure --target=i386 --disable-werror
		make $make_extra_params

		cp grub-core/*.img "${DST_DIR_X86}/"

		for pxe in "" "-pxe"; do
			for debug in "" "-debug"; do
				make_image "i386-pc" "$debug" "$pxe"
			done
		done
	fi

	echo -e "${CC}=== Building GRUB for $ARCHITECTURE EFI ===========================${CN}"
	make distclean || true
	./configure --target="$(uname -m)" --disable-werror --with-platform=efi
	make $make_extra_params

	for debug in "" "-debug"; do
		make_image "$GRUB_FORMAT" "$debug" ""
	done

	set +x
}

prepare_source
apply_patches
${update_patches} && exit 0
build

#make_image "x86_64-efi"
