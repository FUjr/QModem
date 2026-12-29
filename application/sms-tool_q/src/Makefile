DIRS = pdu_lib

#CROSS_COMPILE=mips-openwrt-linux-
#CC = $(CROSS_COMPILE)gcc
#STRIP = $(CROSS_COMPILE)strip
#CFLAGS = -O2
EXE = sms_tool

OBJS = pdu_lib/pdu.o pdu_lib/ucs2_to_utf8.o

all: $(EXE)

$(EXE): sms_main.o pdu_lib
	$(CC) $(CFLAGS) $(LDFLAGS) sms_main.o $(OBJS) -o $(EXE) -lm

sms_main.o:
	$(CC) $(CPPFLAGS) $(CFLAGS) -c sms_main.c -o $@

pdu_lib: force_look
	$(MAKE) -C pdu_lib CROSS_COMPILE=$(CROSS_COMPILE) CPPFLAGS="$(CPPFLAGS)" CFLAGS="$(CFLAGS)" LDFLAGS="$(LDFLAGS)"

clean:
	rm -rf *.o sms_tool
	for d in $(DIRS); do (cd $$d; $(MAKE) clean); done

force_look:
	true

