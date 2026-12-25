CC      ?= gcc
CFLAGS  ?= -O2 -Wall -Wextra -Werror
LDFLAGS ?= -lX11 -lXtst

TARGET  := deskpod-keyfix

.PHONY: all clean

all: $(TARGET)

$(TARGET): keyfix.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

clean:
	rm -f $(TARGET)
