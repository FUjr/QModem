CC ?= gcc
override CFLAGS += -Wall -std=c99
LIBS := -ljson-c

TARGET = sms_forwarder
SOURCES = main.c

all: $(TARGET)

$(TARGET): $(SOURCES)
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LDFLAGS) -o $@ $^ $(LIBS)

debug_test: debug_test.c
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LDFLAGS) -o $@ $^ $(LIBS)

clean:
	rm -f $(TARGET) debug_test

.PHONY: all clean
