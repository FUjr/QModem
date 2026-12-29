TARGET = tom_modem
ENABLE_UBUS_DAEMON ?= n

# Check for UBUS daemon support
ifeq ($(ENABLE_UBUS_DAEMON),y)
    LIBS := -lubus -lubox -ljson-c -lblobmsg_json -lqmodem-sms
    SRCS = main.c utils.c operations.c transport.c ttydevice.c ubus_client.c
else
    # TTY-only mode (tom_modem_v1 compatibility)
    LIBS := -lqmodem-sms
    SRCS = main.c utils.c operations.c transport.c ttydevice.c
endif

OBJS = $(SRCS:.c=.o)

$(TARGET): $(OBJS)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $^ $(LIBS)

%.o: %.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@

.PHONY: clean
clean:
	rm -rf *.o *.*~ *~ *.swap
	rm -rf $(TARGET)
depend:
	$(CC) $(CFLAGS) -MM $(SRCS) > .depend

# 包含依赖文件
ifneq "$(wildcard .depend)" ""
include .depend
endif
