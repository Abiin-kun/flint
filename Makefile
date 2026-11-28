.POSIX:

VERSION = 0.8.5

ZIG = zig
OPTIMIZE = ReleaseFast
WAYLAND = true

PREFIX = /usr/local
MANPREFIX = $(PREFIX)/share/man
ICONPREFIX = $(PREFIX)/share/pixmaps
ICONNAME = flint.png

all: flint

flint:
	$(ZIG) build -Doptimize=$(OPTIMIZE) -Dicon=$(ICONPREFIX)/$(ICONNAME) -Dwayland=$(WAYLAND)

clean:
	rm -rf zig-out .zig-cache

install: flint
	mkdir -p $(DESTDIR)$(PREFIX)/bin
	cp -f zig-out/bin/flint $(DESTDIR)$(PREFIX)/bin
	cp -f flint-copyout $(DESTDIR)$(PREFIX)/bin
	cp -f flint-urlhandler $(DESTDIR)$(PREFIX)/bin
	chmod 755 $(DESTDIR)$(PREFIX)/bin/flint
	chmod 755 $(DESTDIR)$(PREFIX)/bin/flint-copyout
	chmod 755 $(DESTDIR)$(PREFIX)/bin/flint-urlhandler
	mkdir -p $(DESTDIR)$(MANPREFIX)/man1
	sed "s/VERSION/$(VERSION)/g" < flint.1 > $(DESTDIR)$(MANPREFIX)/man1/flint.1
	chmod 644 $(DESTDIR)$(MANPREFIX)/man1/flint.1
	tic -sx flint.info
	@echo Please see the README file regarding the terminfo entry of flint.
	mkdir -p $(DESTDIR)$(ICONPREFIX)
	[ -f $(ICONNAME) ] && cp -f $(ICONNAME) $(DESTDIR)$(ICONPREFIX) || :
	mkdir -p $(DESTDIR)$(PREFIX)/share/applications
	cp -f flint.desktop $(DESTDIR)$(PREFIX)/share/applications
	mkdir -p $(DESTDIR)$(PREFIX)/share/flint
	cp -f config.example $(DESTDIR)$(PREFIX)/share/flint/config.example

uninstall:
	rm -f $(DESTDIR)$(PREFIX)/bin/flint
	rm -f $(DESTDIR)$(PREFIX)/bin/flint-copyout
	rm -f $(DESTDIR)$(PREFIX)/bin/flint-urlhandler
	rm -f $(DESTDIR)$(MANPREFIX)/man1/flint.1
	rm -f $(DESTDIR)$(ICONPREFIX)/$(ICONNAME)
	rm -f $(DESTDIR)$(PREFIX)/share/applications/flint.desktop
	rm -rf $(DESTDIR)$(PREFIX)/share/flint

.PHONY: all flint clean install uninstall
