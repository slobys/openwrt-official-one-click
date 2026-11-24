#!/usr/bin/env python3
"""Isolated shell regression tests; fake block nodes are never attached to disks.
Run: python3 tests/test_expand.py (requires sudo -n chroot, BusyBox and dash).
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
PRIV = [] if os.getuid() == 0 else ['sudo', '-n']


class ExpandTest(unittest.TestCase):
    shell = '/bin/sh'

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='openwrt-expand-test-')
        self.root = Path(self.tmp.name)
        for d in ['bin', 'mock', 'proc/self', 'sys/dev/block', 'dev', 'project', 'root', 'state', 'tmp']:
            (self.root / d).mkdir(parents=True, exist_ok=True)
        for binary in ['/usr/bin/busybox', '/bin/dash']:
            self.copy_binary(binary, '/bin/' + Path(binary).name)
        for applet in ['sh', 'awk', 'cat', 'readlink', 'dirname', 'basename', 'tr', 'grep', 'sed', 'mktemp', 'sync', 'mkdir', 'rm', 'sleep', 'wc', 'id']:
            (self.root / 'bin' / applet).symlink_to('/bin/busybox')
        for f in ['common.sh', 'expand-overlay.sh']:
            shutil.copy(REPO / f, self.root / 'project' / f)
        self.write('proc/self/mountinfo', '1 0 254:2 / / rw,noatime - ext4 /dev/root rw\n')
        self.write('state/events', '')
        self.write('state/end', '245759\n')
        self.write('state/config', 'SECTOR_BYTES=512\nDISK_SECTORS=4194304\nSTART=32768\nLABEL=msdos\nPART_TYPE=ext4\n')
        self.sysdir = self.root / 'sys/devices/block/vda/vda2'
        self.sysdir.mkdir(parents=True)
        (self.sysdir / 'partition').write_text('2\n')
        (self.sysdir / 'start').write_text('32768\n')
        (self.sysdir / 'size').write_text('212992\n')
        (self.root / 'sys/dev/block/254:2').symlink_to('/sys/devices/block/vda/vda2')
        for device, minor in [('vda', '0'), ('vda2', '2'), ('null', '3')]:
            kind = 'c' if device == 'null' else 'b'
            major = '1' if device == 'null' else '254'
            subprocess.run(PRIV + ['mknod', str(self.root / 'dev' / device), kind, major, minor], check=True)
        self.mock('df', 'echo "/dev/root 100M 15M 81M 16% /"')
        self.mock('dd', '''echo "dd $*" >> /state/events
[ ! -f /state/fail-backup ] || exit 1
for a in "$@"; do case "$a" in of=*) : > "${a#of=}" ;; esac; done''')
        self.mock('resize2fs', '''echo "resize2fs $*" >> /state/events
[ ! -f /state/fail-fs ]''')
        self.mock('partprobe', '''echo "partprobe $*" >> /state/events
[ ! -f /state/stale ] || exit 1
. /state/config
e=$(cat /state/end)
echo $(((e - START + 1) * SECTOR_BYTES / 512)) > "$(readlink -f /sys/dev/block/254:2)/size"''')
        self.mock('parted', '''. /state/config
case " $* " in
    *" resizepart "*)
        echo "parted $*" >> /state/events
        [ ! -f /state/fail-partition ] || exit 1
        for last do :; done
        echo "${last%s}" > /state/end
        rm -f /state/read-warning
        [ ! -f /state/partial-partition ] || exit 1
        exit 0 ;;
esac
e=$(cat /state/end)
printf 'BYT;\n/dev/vda:%ss:virtblk:%s:%s:%s:disk:;\n' "$DISK_SECTORS" "$SECTOR_BYTES" "$SECTOR_BYTES" "$LABEL"
printf '1:256s:%ss:%ss:%s:boot:;\n' "$((START-1))" "$((START-256))" "$PART_TYPE"
printf '2:%ss:%ss:%ss:%s:root:;\n' "$START" "$e" "$((e-START+1))" "$PART_TYPE"
[ ! -f /state/extra ] || cat /state/extra
[ ! -f /state/read-warning ]''')
        self.mock('apk', 'echo "apk $*" >> /state/events; exit 1')
        self.mock('mkfs.ext4', 'echo FORBIDDEN-MKFS >> /state/events; exit 99')
        self.mock('uci', 'echo FORBIDDEN-UCI >> /state/events; exit 99')

    def copy_binary(self, source, target):
        dest = self.root / target.lstrip('/')
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(source, dest)
        output = subprocess.check_output(['ldd', source], text=True)
        for token in output.split():
            if token.startswith('/'):
                dep = self.root / token.lstrip('/')
                dep.parent.mkdir(parents=True, exist_ok=True)
                if not dep.exists():
                    shutil.copy(token, dep)

    def write(self, name, text):
        (self.root / name).write_text(text)

    def mock(self, name, body):
        path = self.root / 'mock' / name
        path.write_text('#!/bin/sh\n' + body + '\n')
        path.chmod(0o755)

    def config(self, **kw):
        with (self.root / 'state/config').open('a') as out:
            for key, value in kw.items():
                out.write(f'{key}={value}\n')

    def run_script(self, answers='all\nyes\n'):
        p = subprocess.run(PRIV + ['chroot', str(self.root), '/bin/busybox', 'env', 'PATH=/mock:/bin', self.shell, '/project/expand-overlay.sh'], input=answers, text=True, capture_output=True, timeout=10)
        events = self.root / 'state/events'
        self.events = events.read_text() if events.exists() else ''
        self.output = p.stdout + p.stderr
        self.assertNotIn('FORBIDDEN', self.events, self.output)
        return p

    def assert_no_writes(self):
        self.assertEqual(self.events, '', self.output)

    def test_ext4_dev_root_all(self):
        p = self.run_script()
        self.assertEqual(p.returncode, 0, self.output)
        self.assertIn('EXT4 根分区扩容完成', self.output)
        self.assertIn('resizepart 2 4161535s', self.events)
        self.assertIn('resize2fs /dev/vda2', self.events)
        self.assertLess(self.events.index('dd '), self.events.index('parted '))

    def test_explicit_size(self):
        p = self.run_script('1024M\nyes\n')
        self.assertEqual(p.returncode, 0, self.output)
        self.assertIn('resizepart 2 2129919s', self.events)

    def test_leading_zero_decimal(self):
        p = self.run_script('01024M\nyes\n')
        self.assertEqual(p.returncode, 0, self.output)
        self.assertIn('resizepart 2 2129919s', self.events)

    def test_invalid_sizes_no_writes(self):
        for size in ['0', '-1G', '1.5G', '2T', '2G', '99999999G', '1;reboot', '511M']:
            with self.subTest(size=size):
                self.assertNotEqual(self.run_script(size+'\nyes\n').returncode, 0, self.output)
                self.assert_no_writes()

    def test_cancel_and_eof(self):
        for answers in ['all\nno\n', 'all\n', '']:
            self.assertNotEqual(self.run_script(answers).returncode, 0, self.output)
            self.assert_no_writes()

    def test_not_last_partition(self):
        self.write('state/extra', '3:300000s:400000s:100001s:primary:data:;\n')
        self.assertNotEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('不是磁盘末尾分区', self.output)
        self.assert_no_writes()

    def test_kernel_table_mismatch(self):
        (self.sysdir/'size').write_text('200000\n')
        self.assertNotEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('内核尚未识别', self.output)
        self.assert_no_writes()

    def test_reboot_resume(self):
        self.write('state/stale', '')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('文件系统扩容尚未完成', self.output)
        self.assertNotIn('resize2fs', self.events)
        # Simulate a reboot exposing the on-disk size, then run again.
        (self.sysdir/'size').write_text(str(4161535-32768+1))
        self.write('state/events', '')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('resize2fs', self.events)
        self.assertNotIn('resizepart', self.events)

    def test_4k_sectors_gpt(self):
        self.config(SECTOR_BYTES=4096, DISK_SECTORS=524288, START=4096, LABEL='gpt')
        self.write('state/end', '30719\n')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('resizepart 2 520191s', self.events)

    def test_mmc_nvme_and_sata_device_names(self):
        for disk, part in [('mmcblk0','mmcblk0p2'), ('nvme0n1','nvme0n1p2'), ('sda','sda2')]:
            with self.subTest(disk=disk):
                target = self.root / 'sys/devices/block' / disk / part
                target.mkdir(parents=True)
                for name in ['partition','start','size']:
                    shutil.copy(self.sysdir / name, target / name)
                link = self.root / 'sys/dev/block/254:2'
                link.unlink()
                link.symlink_to('/sys/devices/block/'+disk+'/'+part)
                for name in [disk,part]:
                    subprocess.run(PRIV + ['mknod', str(self.root/'dev'/name), 'b','254','2'],check=True)
                self.write('state/end', '245759\n')
                self.write('state/events', '')
                self.assertEqual(self.run_script().returncode, 0, self.output)
                self.assertIn('resize2fs /dev/'+part, self.events)

    def test_gpt_warning_with_valid_table(self):
        self.config(LABEL='gpt')
        self.write('state/read-warning', '')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('resize2fs', self.events)

    def test_install_resize2fs_separate_package(self):
        (self.root/'mock/resize2fs').unlink()
        self.mock('apk', """echo "apk $*" >> /state/events
[ "$1" != update ] || exit 1
[ "$2" = resize2fs ] || exit 1
printf '#!/bin/sh\\necho "resize2fs $*" >> /state/events\\n' > /mock/resize2fs
chmod +x /mock/resize2fs""")
        (self.root/'bin/chmod').symlink_to('/bin/busybox')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('apk add resize2fs', self.events)

    def test_gpt_bios_partition_number_is_not_position(self):
        self.config(LABEL='gpt')
        self.write('state/extra', '128:34s:255s:222s:::bios_grub;\n')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('resize2fs', self.events)

    def test_already_full_partition_only_grows_filesystem(self):
        self.write('state/end', '4194303\n')
        (self.sysdir/'size').write_text(str(4194304-32768)+'\n')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('resize2fs', self.events)
        self.assertNotIn('resizepart', self.events)

    def test_backup_failure(self):
        self.write('state/fail-backup', '')
        self.assertNotEqual(self.run_script().returncode, 0, self.output)
        self.assertNotIn('parted', self.events)
        self.assertNotIn('resize2fs', self.events)

    def test_partition_failure(self):
        self.write('state/fail-partition', '')
        self.assertNotEqual(self.run_script().returncode, 0, self.output)
        self.assertNotIn('resize2fs', self.events)

    def test_partition_written_despite_error(self):
        self.write('state/partial-partition', '')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('resize2fs', self.events)

    def test_filesystem_failure_not_success(self):
        self.write('state/fail-fs', '')
        self.assertNotEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('文件系统扩容失败', self.output)
        self.assertNotIn('EXT4 根分区扩容完成', self.output)

    def maintenance_mocks(self, remount_ok=True):
        self.mock('resize2fs', 'echo "resize2fs $*" >> /state/events; [ "$1" = -f ] && exit 0; echo "on-line resizing required; Invalid argument"; exit 1')
        self.mock('mount', 'echo "mount $*" >> /state/events; '+('sed -i s/rw,noatime/ro,noatime/ /proc/self/mountinfo' if remount_ok else 'exit 1'))
        self.mock('losetup', 'if [ "$1" = -f ]; then echo /dev/loop0; else echo "losetup $*" >> /state/events; fi')
        self.mock('reboot', 'echo "reboot $*" >> /state/events')

    def test_readonly_loop_fallback_and_reboot(self):
        self.maintenance_mocks()
        self.assertEqual(self.run_script('all\nyes\nyes\n').returncode, 0, self.output)
        self.assertIn('resize2fs -f /dev/loop0', self.events)
        self.assertLess(self.events.index('mount -o remount,ro /'), self.events.index('resize2fs -f'))
        self.assertIn('reboot -f', self.events)
        self.assertNotIn('remount,rw', self.events)
        self.assertNotIn('EXT4 根分区扩容完成', self.output)

    def test_remount_failure_blocks_loop_resize(self):
        self.maintenance_mocks(False)
        self.assertNotEqual(self.run_script('all\nyes\nyes\n').returncode, 0, self.output)
        self.assertNotIn('resize2fs -f', self.events)
        self.assertNotIn('reboot', self.events)

    def test_readonly_remount_must_be_verified(self):
        self.maintenance_mocks()
        self.mock('mount', 'echo "mount $*" >> /state/events')
        self.assertNotEqual(self.run_script('all\nyes\nyes\n').returncode, 0, self.output)
        self.assertNotIn('resize2fs -f', self.events)
        self.assertNotIn('reboot', self.events)

    def test_loop_failure_reboots_without_false_success(self):
        self.maintenance_mocks()
        self.mock('resize2fs', 'echo "resize2fs $*" >> /state/events; [ "$1" = -f ] || echo "on-line resizing required; Invalid argument"; exit 1')
        self.assertNotEqual(self.run_script('all\nyes\nyes\n').returncode, 0, self.output)
        self.assertIn('reboot -f', self.events)
        self.assertIn('只读维护扩容失败', self.output)
        self.assertNotIn('只读维护扩容已执行', self.output)

    def test_decline_maintenance(self):
        self.maintenance_mocks()
        self.assertNotEqual(self.run_script('all\nyes\nno\n').returncode, 0, self.output)
        self.assertNotIn('mount ', self.events)
        self.assertNotIn('resize2fs -f', self.events)
        self.assertNotIn('reboot', self.events)

    def test_cannot_shrink(self):
        self.write('state/end', '3178495\n')  # 1536 MiB
        (self.sysdir/'size').write_text('3145728\n')
        self.assertNotEqual(self.run_script('1G\nyes\n').returncode, 0, self.output)
        self.assertIn('不支持缩小', self.output)
        self.assert_no_writes()

    def test_readonly_and_unsupported(self):
        for line in ['1 0 254:2 / / ro - ext4 /dev/root ro\n', '1 0 254:2 / / rw - squashfs /dev/root rw\n']:
            self.write('proc/self/mountinfo', line)
            self.assertNotEqual(self.run_script().returncode, 0, self.output)
            self.assert_no_writes()

    def test_device_mapper_rejected(self):
        (self.sysdir/'partition').unlink()
        self.assertNotEqual(self.run_script().returncode, 0, self.output)
        self.assert_no_writes()

    def test_existing_overlay_preserved(self):
        self.write('proc/self/mountinfo', '1 0 0:20 / / rw - overlay overlayfs:/overlay rw\n')
        self.mock('df', 'echo "Filesystem blocks used free use mount"; echo "/dev/vda3 100000 15000 81000 16% /overlay"')
        self.assertEqual(self.run_script().returncode, 0, self.output)
        self.assertIn('已经是独立磁盘分区', self.output)
        self.assert_no_writes()

    def tearDown(self):
        if PRIV:
            subprocess.run(PRIV + ['chown', '-hR', str(os.getuid())+':'+str(os.getgid()), str(self.root)], check=True)
        self.tmp.cleanup()


class DashExpandTest(ExpandTest):
    shell = '/bin/dash'


if __name__ == '__main__':
    unittest.main(verbosity=2)
