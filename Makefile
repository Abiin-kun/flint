.POSIX:

VERSION = 0.8.5

ZIG = zig
OPTIMIZE = ReleaseFast
WAYLAND = true

PREFIX = /usr/local
MANPREFIX = $(PREFIX)/share/man
ICONPREFIX = $(PREFIX)/share/pixmaps

all: flint

flint:
	$(ZIG) build -Doptimize=$(OPTIMIZE) -Dicon=$(ICONPREFIX)/flint.png -Dwayland=$(WAYLAND)

clean:
	rm -rf zig-out .zig-cache

install: flint
	mkdir -p $(DESTDIR)$(PREFIX)/bin $(DESTDIR)$(MANPREFIX)/man1 $(DESTDIR)$(ICONPREFIX) \
		$(DESTDIR)$(PREFIX)/share/applications $(DESTDIR)$(PREFIX)/share/flint
	cp -f zig-out/bin/flint scripts/flint-copyout scripts/flint-urlhandler $(DESTDIR)$(PREFIX)/bin
	chmod 755 $(DESTDIR)$(PREFIX)/bin/flint $(DESTDIR)$(PREFIX)/bin/flint-copyout $(DESTDIR)$(PREFIX)/bin/flint-urlhandler
	sed "s/VERSION/$(VERSION)/g" < data/flint.1 > $(DESTDIR)$(MANPREFIX)/man1/flint.1
	chmod 644 $(DESTDIR)$(MANPREFIX)/man1/flint.1
	cp -f data/flint.png $(DESTDIR)$(ICONPREFIX)
	cp -f data/flint.desktop $(DESTDIR)$(PREFIX)/share/applications
	cp -f config.example $(DESTDIR)$(PREFIX)/share/flint/config.example
	tic -sx data/flint.info

uninstall:
	rm -f $(DESTDIR)$(PREFIX)/bin/flint $(DESTDIR)$(PREFIX)/bin/flint-copyout $(DESTDIR)$(PREFIX)/bin/flint-urlhandler
	rm -f $(DESTDIR)$(MANPREFIX)/man1/flint.1 $(DESTDIR)$(ICONPREFIX)/flint.png
	rm -f $(DESTDIR)$(PREFIX)/share/applications/flint.desktop
	rm -rf $(DESTDIR)$(PREFIX)/share/flint

.PHONY: all flint clean install uninstall
