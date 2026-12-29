CC ?= cc
override CFLAGS += -Wall -Wextra -Werror -std=gnu11
LIBS := -lubus -lubox -lblobmsg_json -ljson-c -luci -lsqlite3 -lqmodem-sms
TARGET = qmodem-smsd
OBJECTS = main.o sms_db.o legacy_migrate.o tom_response.o

.PHONY: all clean
all: $(TARGET)
$(TARGET): $(OBJECTS)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $^ $(LIBS)
%.o: %.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@
clean:
	rm -f $(OBJECTS) $(TARGET)
