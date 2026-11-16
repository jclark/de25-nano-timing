# Out-of-tree build of the TIC PTP driver. KDIR is the build tree of the kernel it is for;
# ../build.sh sets it, and makes the package.
KDIR ?= /lib/modules/$(shell uname -r)/build

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) W=1 modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean

.PHONY: all clean
