# Загружает MediaRemoteBridge.dylib внутрь системного perl и запускает поток событий.
# Использование: /usr/bin/perl mediaremote.pl /путь/к/MediaRemoteBridge.dylib
use strict;
use DynaLoader;

my $path = shift or die "usage: mediaremote.pl <dylib>\n";
my $lib = DynaLoader::dl_load_file($path, 0) or die "load failed: " . DynaLoader::dl_error() . "\n";
my $sym = DynaLoader::dl_find_symbol($lib, "bridge_stream") or die "symbol not found\n";
DynaLoader::dl_install_xsub("main::bridge_stream", $sym);
bridge_stream();
