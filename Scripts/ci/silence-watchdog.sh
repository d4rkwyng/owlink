#!/usr/bin/perl
# Scripts/ci/silence-watchdog.sh: run a command; if it prints NO full output
# line for SECONDS, capture evidence, kill it and FAIL. It can only fail: the
# kill path exits 1 even when the command then exits 0. Core perl only (the
# runner's /usr/bin/perl); no `timeout`, no retry.
#
#   Scripts/ci/silence-watchdog.sh [--first-test-limit S] [--evidence-dir DIR]
#                                  [--evidence-cmd CMD] SECONDS -- cmd args...
#
# stdout and stderr of the command are merged and passed through at once,
# byte for byte (64 KB sysread blocks, 1 s select tick).
#
# Two phases: until the first test line the limit is --first-test-limit
# (default: SECONDS), after it SECONDS. A test line is any line matching
# "Test Suite '...' started", "Test Case '...' started", "◇ Test ... started"
# or "Test run started". If no test line ever appears, the first-test limit
# applies throughout (a run with no test lines has not started tests).
# Only full lines (ending in a newline) reset the silence clock; partial
# text is passed through but does not.
#
# On silence, in this order:
#   1. DIR/last-lines.txt gets the last 40 output lines (if --evidence-dir),
#   2. CMD runs under bash with WATCHDOG_EVIDENCE_DIR=DIR in its own process
#      group, which is killed whole after 150 s,
#   3. the command's whole process group gets TERM, then KILL after 5 s,
#   4. "::error::..." names the phase that fired and the last started and
#      passed test,
#   5. exit 1.
# Otherwise the exit status is the command's own (128+N if it died of signal
# N; 127 if it could not be run). After the command exits, what is still in
# the pipe is drained for at most 5 s (a surviving grandchild may keep
# writing).
use strict;
use warnings;
use IO::Select;
use POSIX qw(WNOHANG WIFEXITED WEXITSTATUS WIFSIGNALED WTERMSIG _exit);
use Time::HiRes qw(time sleep);
use File::Path qw(make_path);

my ($dir, $ecmd, $first) = ('', '', '');
my $usage = "usage: silence-watchdog.sh [--first-test-limit S] [--evidence-dir D] [--evidence-cmd C] SECONDS -- cmd...\n";
while (@ARGV) {
    if    ($ARGV[0] eq '--first-test-limit' && @ARGV > 1) { shift; $first = shift }
    elsif ($ARGV[0] eq '--evidence-dir'     && @ARGV > 1) { shift; $dir   = shift }
    elsif ($ARGV[0] eq '--evidence-cmd'     && @ARGV > 1) { shift; $ecmd  = shift }
    else { last }
}
my $limit = shift @ARGV;
for my $v ($limit, ($first eq '' ? () : $first)) {
    if (!defined $v || $v !~ /^[0-9]+$/) { print STDERR $usage; exit 2 }
}
shift @ARGV if @ARGV && $ARGV[0] eq '--';
$first = $limit if $first eq '';
if (!@ARGV) { print STDERR "silence-watchdog: no command\n"; exit 2 }
my @cmd = @ARGV;

$| = 1;
pipe(my $rd, my $wr) or die "pipe: $!";
my $pid = fork();
die "fork: $!" unless defined $pid;
if ($pid == 0) {
    close $rd;
    setpgrp(0, 0);
    open(STDOUT, '>&', $wr) or _exit(127);
    open(STDERR, '>&', $wr) or _exit(127);
    close $wr;
    { exec { $cmd[0] } @cmd; }
    _exit(127);
}
close $wr;
setpgrp($pid, $pid);   # also from the parent side, whichever runs first

my @ring;
my ($last_started, $last_passed) = ('(none)', '(none)');
my ($seen, $pending, $at_bol) = (0, '', 1);
my $last = time;
my ($status, $reaped) = (undef, 0);

sub emit {   # one full line
    my ($l) = @_;
    push @ring, $l; shift @ring if @ring > 40;
    if ($l =~ /Test Suite '.*' started/ || $l =~ /Test run started/) {
        $seen = 1;
        $last_started = $l if $last_started eq '(none)';   # a suite line names the stall when no test has started yet
    }
    if ($l =~ /Test Case '.*' started/ || $l =~ /\xE2\x97\x87 Test .* started/) {
        $seen = 1; $last_started = $l;
    } elsif ($l =~ /Test Case '.*' passed/ || $l =~ /\xE2\x9C\x94 Test .* passed/) {
        $last_passed = $l;
    }
}

sub consume {   # a block of bytes: pass through, then split into lines
    my ($buf) = @_;
    my $off = 0;
    while ($off < length $buf) {   # unbuffered STDOUT, write all
        my $n = syswrite(STDOUT, $buf, length($buf) - $off, $off);
        if (!defined $n) { next if $!{EINTR} || $!{EAGAIN}; last }
        $off += $n;
    }
    $at_bol = (substr($buf, -1) eq "\n") ? 1 : 0;
    $pending .= $buf;
    my $start = 0;
    while ((my $i = index($pending, "\n", $start)) >= 0) {
        emit(substr($pending, $start, $i - $start));
        $start = $i + 1;
        $last = time;
    }
    $pending = substr($pending, $start) if $start;
}

sub reap {   # nonblocking; sets $status once
    return 1 if $reaped;
    my $r = waitpid($pid, WNOHANG);
    if ($r == $pid) {
        my $s = $?;
        $status = WIFEXITED($s) ? WEXITSTATUS($s) : WIFSIGNALED($s) ? 128 + WTERMSIG($s) : 1;
        $reaped = 1;
    }
    return $reaped;
}

sub kill_group {
    kill 'TERM', -$pid;
    my $dl = time + 5;
    while (!reap() && time < $dl) { sleep 0.1 }
    if (!reap()) { kill 'KILL', -$pid; sleep 1; reap() }
}

for my $sig (qw(TERM INT HUP)) {
    $SIG{$sig} = sub { kill_group(); exit 128 + ($sig eq 'TERM' ? 15 : $sig eq 'INT' ? 2 : 1) };
}

my $sel = IO::Select->new($rd);
my ($eof, $silent, $cur) = (0, 0, $first);
while (1) {
    if (!$eof) {
        if ($sel->can_read(1)) {
            my $buf;
            my $n = sysread($rd, $buf, 65536);
            if (!defined $n) { $eof = 1 unless $!{EINTR} || $!{EAGAIN} }
            elsif ($n == 0)  { $eof = 1 }
            else             { consume($buf) }
        }
    } else {
        sleep 0.2;
    }
    if (reap()) {
        # Command is gone: drain what is left for at most 5 s.
        my $dl = time + 5;
        while (!$eof && time < $dl) {
            my $left = $dl - time;
            last unless $sel->can_read($left < 1 ? $left : 1);
            my $buf;
            my $n = sysread($rd, $buf, 65536);
            if (!defined $n) { last unless $!{EINTR} || $!{EAGAIN} }
            elsif ($n == 0)  { last }
            else             { consume($buf) }
        }
        last;
    }
    $cur = $seen ? $limit : $first;
    if (time - $last >= $cur) { $silent = 1; last }
}

if ($silent) {
    emit($pending) if length $pending;
    print "\n" unless $at_bol;
    if ($dir ne '') {
        make_path($dir);
        if (open(my $fh, '>', "$dir/last-lines.txt")) {
            print $fh "$_\n" for @ring;
            close $fh;
        }
    }
    if ($ecmd ne '') {
        # Its own process group, killed whole after 150 s, so nothing it
        # started (simctl) can outlive the step.
        my $ep = fork();
        if (defined $ep && $ep == 0) {
            setpgrp(0, 0);
            open(STDOUT, '>&', \*STDERR);
            $ENV{WATCHDOG_EVIDENCE_DIR} = $dir;
            { exec 'bash', '-c', $ecmd; }
            _exit(127);
        }
        if (defined $ep) {
            setpgrp($ep, $ep);
            my $elim = ($ENV{WATCHDOG_EVIDENCE_LIMIT} // '') =~ /^[0-9]+$/ ? $ENV{WATCHDOG_EVIDENCE_LIMIT} : 150;   # env: self-test only
            my ($edl, $done, $erc) = (time + $elim, 0, 1);
            while (time < $edl) {
                if (waitpid($ep, WNOHANG) == $ep) { ($done, $erc) = (1, $?); last }
                sleep 0.2;
            }
            if (!$done) {
                kill 'KILL', -$ep;
                waitpid($ep, 0);
                print STDERR "silence-watchdog: evidence command timed out after $elim s; its process group was killed\n";
            } elsif ($erc != 0) {
                print STDERR "silence-watchdog: evidence command failed\n";
            }
        }
    }
    kill_group();
    my $span = ($cur % 60 == 0) ? ($cur / 60) . ' min' : "$cur s";
    if ($seen) {
        print "::error::ios-test silent for $span after $last_started (last passed: $last_passed)\n";
    } else {
        print "::error::ios-test silent for $span before the first test (no test line yet)\n";
    }
    exit 1;
}

exit(defined $status ? $status : 1);
