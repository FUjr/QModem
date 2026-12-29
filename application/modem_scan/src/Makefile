override CFLAGS += -Wall -Wextra -std=c99 -D_GNU_SOURCE
LIBS := -ljson-c -lpthread

TARGETS = modem_scand modem_scanc

.PHONY: all clean install

all: $(TARGETS)

modem_scand: modem_scand.o
	$(CC) $(CFLAGS) $(LDFLAGS) $^ -o $@ $(LIBS)

modem_scanc: modem_scanc.o
	$(CC) $(CFLAGS) $(LDFLAGS) $^ -o $@

%.o: %.c modem_scan_common.h
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@

clean:
	rm -f *.o $(TARGETS)

install: all
	install -D modem_scand $(DESTDIR)/usr/bin/modem_scand
	install -D modem_scanc $(DESTDIR)/usr/bin/modem_scanc
