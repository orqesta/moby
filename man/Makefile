prefix = /usr/local
mandir = $(prefix)/man
INSTALL = install
INSTALL_DATA = ${INSTALL} -m 644

# Use Go's native tool directive; the executable lives in the Go build cache.
export GOWORK := off
export GOFLAGS := -mod=readonly
export GOTOOLCHAIN := local
export GOPROXY := https://proxy.golang.org
export GOSUMDB := sum.golang.org
export GOPRIVATE :=
export GONOPROXY := none
export GONOSUMDB := none
export GOINSECURE :=
.DEFAULT_GOAL := all

ALL_PAGES := $(wildcard *.*.md)

# Determine which manual sections we are generating pages for
# by isolating the last part of the filename before the extension
# and eliminating duplicates.
man_section = $(lastword $(subst ., ,$(1)))
sections := $(sort $(foreach page,$(ALL_PAGES:.md=),$(call man_section,$(page))))

# Dynamically generate pattern rules for each manual section
# so make knows how to build a target like man8/dockerd.8.
define MANPAGE_template
man$(1)/%.$(1): %.$(1).md go.mod go.sum | man$(1)
	go tool go-md2man -in $< -out $@
endef
$(foreach sec,$(sections),$(eval $(call MANPAGE_template,$(sec))))

# Default target: build all man pages.
all: $(foreach page,$(ALL_PAGES:.md=),man$(call man_section,$(page))/$(page))

# Target for creating the man{1..8} directories as needed.
.PRECIOUS: man%
man%:
	mkdir -p $@

.PHONY: install
install: all
	@set -ex; \
	for sec in $(sections); do \
		$(INSTALL) -d $(DESTDIR)$(mandir)/man$$sec && \
		$(INSTALL_DATA) man$$sec/* $(DESTDIR)$(mandir)/man$$sec; \
	done

.PHONY: clean
clean:
	rm -rf $(foreach sec,$(sections),man$(sec))
