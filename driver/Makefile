# Out-of-tree build of the TIC PTP driver for derby (see ../README.md).
KDIR ?= $(HOME)/obj/de25-nano-tic-derby

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) W=1 modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean

.PHONY: all clean
