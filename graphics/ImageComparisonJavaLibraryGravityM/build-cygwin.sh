#!/usr/bin/env bash

# Checks the Gravity files the Gravity converter generated. The Gravity files are the Goose converter's output translated
# to Gravity (64 bit Int, double Float), so a project is one program like Goose, Berry and Ring: the hand written runtime,
# the Gravity sources of the dependencies (META-INF/gravity/src of their jars) and this project are copied to one tree and
# GravityProgramGenerator writes jprogram.gravity (class ids, the runtime core, the double literals, every file, method
# dispatchers, field accessors, stubs for classes of dependencies Maven does not add, which are reported, and func main).
# The generator checks the program statically (missing classes, unresolved members, undefined functions, argument counts,
# undeclared names, literal keys, members and missing operators in translated code: a Gravity function takes any number of
# arguments and a method is found by the dispatchers), then gravity -c compiles it (a SYNTAX or SEMANTIC ERROR, such as an
# identifier no scope declares, fails it; the error line is mapped back to its file) and gravity -x runs the compiled
# program: the runtime setup, the String literals and every static initializer, then "Gravity program initialized".
# Gravity exits 0 even after an error, so any ERROR line or a missing initialized line fails the module.
# The program is run from the compiled file (gravity -x), not compiled and run in one process: gravity.exe frees the
# compiled closure when its garbage collector runs while the compiler's objects move to the VM (a large program crashes).
# This project's sources are written to <output>/src.
# Arguments: source_dir output_dir object_dir dependency_dir runtime_dir compiler "flags" artifactId fail_on_error
# compiler: gravity.exe (the environment variable GRAVITY, when set, is used instead, so the executable can move);
# flags: the run's timeout in seconds

set -uo pipefail

export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"
export LC_ALL=C

source_dir="$(cygpath -u "$1")"
output_dir="$(cygpath -u "$2")"
object_dir="$(cygpath -u "$3")"
dependency_dir="$(cygpath -u "$4")"
runtime_dir="$(cygpath -u "$5")"
compiler="$(cygpath -u "${GRAVITY:-$6}")"
read -r -a compiler_flags <<< "$7"
artifact="$8"
fail_on_error="${9:-true}"
run_seconds="${compiler_flags[0]:-600}"
generator="G:/mnt/bc/mydev/work/allbinary_src/JavaAsXmlToLanguageLibraryM/src/main/java/org/allbinary/converter/gravity/GravityProgramGenerator.java"

if [ ! -d "$source_dir" ]; then
    echo "No Gravity sources: $source_dir"
    exit 0
fi
if [ ! -x "$compiler" ]; then
    echo "Gravity compiler not found: $compiler"
    echo "Gravity build failed: $artifact" >&2
    exit 1
fi
rm -rf "$output_dir" "$object_dir"
tree="$object_dir/tree"
mkdir -p "$output_dir/src" "$output_dir/modules/$artifact" "$tree"
cp -R "$source_dir/." "$output_dir/src/"
# The sources again under modules/<artifactId>: all dependency jars are unpacked into one folder, so a class two modules
# have (a platform variant and its No*/Null*/None* stub) is only told apart there
cp -R "$source_dir/." "$output_dir/modules/$artifact/"
cp -R "$runtime_dir/." "$tree/"
if [ -d "$dependency_dir/src" ]; then
    cp -R "$dependency_dir/src/." "$tree/"
fi
# A file more dependency modules have: the one of a module that is not a No*/Null*/None* stub, else the one with more
# functions (a superset satisfies code written against the smaller one), as for Goose
if [ -d "$dependency_dir/modules" ]; then
    perl -e '
        use strict;
        my ($modules, $target) = @ARGV;
        my %candidates;
        opendir(my $dir, $modules) or exit 0;
        my @names = sort grep { !/^\./ && -d "$modules/$_" } readdir($dir);
        closedir($dir);
        for my $module (@names) {
            my @stack = ("");
            while (@stack) {
                my $relative = shift @stack;
                my $path = $relative eq "" ? "$modules/$module" : "$modules/$module/$relative";
                if (-d $path) {
                    opendir(my $sub, $path) or next;
                    push @stack, map { $relative eq "" ? $_ : "$relative/$_" } grep { !/^\./ } readdir($sub);
                    closedir($sub);
                } elsif ($relative =~ /\.gravity$/) {
                    push @{$candidates{$relative}}, $module;
                }
            }
        }
        sub stub { return $_[0] =~ /^(No|Null|None)[A-Z]/ ? 1 : 0; }
        sub members {
            my ($file) = @_;
            open(my $in, "<", $file) or return 0;
            my $count = 0;
            while (my $line = <$in>) { $count++ if $line =~ /^func [A-Za-z_][A-Za-z0-9_]*\(/; }
            close($in);
            return $count;
        }
        for my $relative (sort keys %candidates) {
            my @list = @{$candidates{$relative}};
            next if @list < 2;
            my $best = $list[0];
            for my $module (@list[1..$#list]) {
                my ($a, $b) = (stub($best), stub($module));
                if ($a != $b) {
                    $best = $module if $a;
                } elsif (members("$modules/$module/$relative") > members("$modules/$best/$relative")) {
                    $best = $module;
                }
            }
            print "Gravity duplicate file $relative: using $best (of @list)\n";
            system("cp", "$modules/$best/$relative", "$target/$relative");
        }
    ' "$dependency_dir/modules" "$tree"
fi
cp -R "$source_dir/." "$tree/"
echo "Gravity files: $(find "$source_dir" -type f -name '*.gravity' | wc -l)"

# A deep project folder plus a deep package can pass the Windows 260 character path limit, so the program is made in a
# short temporary copy of the tree
short_tree="$(mktemp -d /tmp/gravityXXXXXX)"
trap 'rm -rf "$short_tree"' EXIT
cp -R "$tree/." "$short_tree/"
cd "$short_tree" || exit 1
generated="$(java "$generator" . jprogram.gravity)" || { echo "$generated"; exit 1; }
echo "$generated"
# The classes the program has, so an optional dependency adder adds only classes no file defines
grep -h -o -E "^// j(class|interface) [A-Za-z0-9_]+" -r --include='*.gravity' . | sed 's/^.* //' | sort -u > "$object_dir/defined.txt"
cp jprogram.gravity "$object_dir/"

errors=0
status=0
# A class no file of the program defines, a member or virtual method no class of the program has, a function no file
# defines or called with another argument count, an undeclared name, a missing literal, a duplicate function or Gravity
# syntax the translator never writes: the module fails
findings="$(echo "$generated" | grep -c -E '^Gravity (missing class|unresolved|undefined function|arity|undeclared|missing literal|syntax|duplicate function|findings not shown):')"
errors=$((errors + findings))
# The compile (nothing runs): an error line is mapped back to the "// jfile" before it. gravity -c keeps an old output
# file when it fails, so it is removed first.
rm -f jprogram.json
compile_output="$(timeout 900 "$compiler" -c jprogram.gravity -o jprogram.json < /dev/null 2>&1)"
compile_status=$?
if [ "$compile_status" != "0" ] || echo "$compile_output" | grep -q -E 'ERROR' || [ ! -s jprogram.json ]; then
    echo "$compile_output" | head -20
    line="$(echo "$compile_output" | grep -o -E 'ERROR on [0-9]+ \([0-9]+' | head -1 | sed 's/.*(//')"
    if [ -n "$line" ]; then
        echo "Gravity compile error in: $(head -n "$line" jprogram.gravity | grep '^// jfile ' | tail -1 | sed 's/^\/\/ jfile //') (program line $line)"
        sed -n "${line}p" jprogram.gravity | cut -c1-300
    fi
    errors=$((errors + 1))
    status="compile $compile_status"
else
    # The run of the compiled program (stdin closed): the runtime setup, the String literals and every static
    # initializer (Gravity reports an error with a RUNTIME ERROR line and exits 0; the time limit 124)
    output="$(timeout "$run_seconds" "$compiler" -x jprogram.json < /dev/null 2>&1)"
    status=$?
    echo "$output" | head -60
    if [ "$status" != "0" ] || echo "$output" | grep -q -E 'ERROR|Error while loading' || ! echo "$output" | grep -q "^Gravity program initialized"; then
        errors=$((errors + 1))
    fi
fi
if [ "$errors" = "0" ]; then
    echo "Gravity checked: $artifact"
    exit 0
fi
echo "Gravity errors: $errors (generator findings $findings, gravity exit $status)"
echo "Gravity build failed: $artifact" >&2
if [ "$fail_on_error" = "true" ]; then
    exit 1
fi
exit 0
