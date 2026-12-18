
preflight:
	@set -eu; \
	 fail() { echo "✗ $$1"; exit 1; }; \
	 git diff --quiet && git diff --cached --quiet || fail "Uncommitted changes."; \
	 git fetch --quiet origin; \
	 [ "$$(git rev-parse HEAD)" = "$$(git rev-parse origin/main)" ] \
	   || fail "HEAD is not origin/main - push or pull first."; \
	 SHA=$$(git rev-parse HEAD); \
	 CI=$$(gh run list --repo $(GITHUB_REPO) --workflow build.yml --commit $$SHA \
	   --limit 1 --json conclusion -q '.[0].conclusion'); \
	 [ "$$CI" = "success" ] \
	   || fail "build.yml on HEAD ($$SHA): $${CI:-no run} - run make ci first."; \
	 grep -Eq "^## \[$(VERSION)\] (-|—) [0-9]{4}-[0-9]{2}-[0-9]{2}" CHANGELOG.md \
	   || fail "CHANGELOG.md has no dated $(VERSION) entry."; \
	 grep -q '^version *= *"$(VERSION)"' web/i18n/common.toml \
	   || fail "web/i18n/common.toml is not at $(VERSION)."; \
	 python3 -c "import json, sys; v = lambda s: tuple(map(int, s.split('.'))); \
	   sys.exit(v(json.load(open('web/version.json'))['version']) >= v('$(VERSION)'))" \
	   || fail "web/version.json already announces $(VERSION) or later."; \
	 echo "✓ Ready to tag v$(VERSION)."

check-ci:
	@set -eu; \
	 SHA=$$(git rev-parse "v$(VERSION)^{commit}"); \
	 STATUS=$$(gh run list --repo $(GITHUB_REPO) --workflow build.yml --event push --commit $$SHA \
	   --limit 1 --json conclusion -q '.[0].conclusion'); \
	 [ "$$STATUS" = "success" ] \
	   || { echo "✗ build.yml on v$(VERSION) ($$SHA): $${STATUS:-no run}."; exit 1; }; \
	 echo "✓ CI green on v$(VERSION)."


ci:
	git push origin main
	gh workflow run build.yml --repo $(GITHUB_REPO) --ref main
	open "https://github.com/$(GITHUB_REPO)/actions"

tag: preflight
	@set -eu; \
	 TAG=v$(VERSION); \
	 git rev-parse "$$TAG" >/dev/null 2>&1 \
	   && { echo "Tag $$TAG already exists."; exit 1; } || true; \
	 git tag -m "$$TAG" "$$TAG"; \
	 git push origin main "$$TAG"; \
	 open "https://github.com/$(GITHUB_REPO)/actions"; \
	 echo "Tagged and pushed $$TAG - opening Actions."


retag:
	@TAG=v$(VERSION); \
	 git tag -d "$$TAG"; \
	 git push origin ":refs/tags/$$TAG"
	$(MAKE) tag


define bump-version
	@NEW=$$(cat VERSION); \
	 DATE=$$(date +"%Y-%m-%d"); \
	 RFC_DATE=$$(date -R); \
	 RPM_DATE=$$(LC_ALL=C date +"%a %b %d %Y"); \
	 MAINT="Romain d'Alverny <rwx@romaindalverny.com>"; \
	 sed -i '' "s/^# Changelog$$/# Changelog\n\n## [$$NEW] - $$DATE\n/" CHANGELOG.md; \
	 { printf 'desgrana (%s-1) unstable; urgency=medium\n\n  * Release %s.\n\n -- %s  %s\n\n' \
	     "$$NEW" "$$NEW" "$$MAINT" "$$RFC_DATE"; \
	   cat packaging/linux/deb/debian/changelog; } > /tmp/_deb_changelog \
	 && mv /tmp/_deb_changelog packaging/linux/deb/debian/changelog; \
	 sed -i '' "1s/\"[0-9-]*\" \"desgrana [0-9.]*\"/\"$$DATE\" \"desgrana $$NEW\"/" \
	   packaging/linux/deb/debian/desgrana.1 packaging/linux/deb/debian/desgrana-gui.1; \
	 awk -v head="* $$RPM_DATE $$MAINT - $$NEW-1" -v body="- Release $$NEW." \
	   '{ print } /^%changelog$$/ { print head; print body; print "" }' \
	   packaging/linux/rpm/desgrana.spec > /tmp/_rpm_spec \
	 && mv /tmp/_rpm_spec packaging/linux/rpm/desgrana.spec; \
	 echo "Version → $$NEW  (CHANGELOG.md + debian/changelog + rpm spec + man pages updated)"
endef

patch:
	@python3 -c "v=open('VERSION').read().strip().split('.');v=v+['0'] if len(v)<3 else v;v[2]=str(int(v[2])+1);open('VERSION','w').write('.'.join(v))"
	$(bump-version)

minor:
	@python3 -c "v=open('VERSION').read().strip().split('.');v=v+['0'] if len(v)<3 else v;v[1]=str(int(v[1])+1);v[2]='0';open('VERSION','w').write('.'.join(v))"
	$(bump-version)


#
check-builds:
	gh workflow run codeql.yml

fetch-artifacts: check-ci
	mkdir -p dist
	RUN_ID=$$(gh run list --repo $(GITHUB_REPO) \
		--workflow build.yml --event push --status success \
		--commit $$(git rev-parse "v$(VERSION)^{commit}") \
		--limit 1 --json databaseId -q '.[0].databaseId'); \
	echo "Fetching from run $$RUN_ID…"; \
	gh run download $$RUN_ID --repo $(GITHUB_REPO) \
		--pattern "desgrana-*-linux-*" \
		--pattern "desgrana-*-windows-setup" \
		--dir dist/.tmp
	find dist/.tmp -type f \( \( -name "*.deb" ! -name "*dbgsym*" \) -o -name "*.rpm" -o -name "*-setup.exe" \) \
		-exec mv {} dist/ \;
	rm -rf dist/.tmp
	@echo "CI artifacts → $(DIST)"
	@ls -lh $(DIST)

update-cask:
	bash packaging/macos/update-cask.sh \
		"$(VERSION)" \
		"$(DIST)/Desgrana-$(VERSION).dmg"

# update-cask
shasums: #fetch-artifacts
	cd $(DIST) && shasum -a 256 *.dmg *.deb *.rpm *.exe 2>/dev/null > SHA256SUMS
	@echo "SHA256SUMS → $(DIST)/SHA256SUMS"

RELEASE_NOTES := $(DIST)/RELEASE_NOTES.md

release-notes:
	@mkdir -p $(DIST)
	@awk -v head="## [$(VERSION)] " \
	  'index($$0, head) == 1 { on = 1; next } on && /^## \[/ { exit } on { print }' \
	  CHANGELOG.md > $(RELEASE_NOTES)
	@grep -q '[^[:space:]]' $(RELEASE_NOTES) \
	  || { echo "✗ No CHANGELOG.md section for $(VERSION)."; exit 1; }
	@echo "Release notes → $(RELEASE_NOTES)"

release: shasums verify-dmg release-notes
	gh release create "v$(VERSION)" \
		--draft \
		$(DIST)/Desgrana-$(VERSION).dmg \
		$(DIST)/*.deb \
		$(DIST)/*.rpm \
		$(DIST)/*-setup.exe \
		$(DIST)/SHA256SUMS \
		--title "Desgrana $(VERSION)" \
		--notes-file $(RELEASE_NOTES)

shipit: check-ci notarize verify-dmg fetch-artifacts release
	# sed -i '' \
	# 	-e 's|href="[^"]*Desgrana-[0-9.]*\.dmg"|href="$(GITHUB_BASE)/v$(VERSION)/Desgrana-$(VERSION).dmg"|' \
	# 	-e 's|Download Desgrana [0-9.]* ([^)]*)|Download Desgrana $(VERSION) ($(DATE))|' \
	# 	web/index.html
	# @echo "web/index.html → $(VERSION) ($(DATE))"

	python3 -c "import json; f='web/version.json'; d=json.load(open(f)); d['version']='$(VERSION)'; d['url']='https://github.com/$(GITHUB_REPO)/releases/tag/v$(VERSION)'; json.dump(d, open(f,'w'), indent=2); open(f,'a').write('\n')"
	@echo "web/version.json → $(VERSION)"

	@echo "dist/ contains: $$(ls $(DIST))"


test-update-check:
	python3 desgrana/Tests/test_update_check.py


web:
	uv run scripts/build_web.py


FADE := 0.4

web/demo.mp4: web/demo.mov
	@dur=$$(ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $<); \
	st_out=$$(awk "BEGIN{print $$dur - $(FADE)}"); \
	ffmpeg -i $< \
		-vf "scale=trunc(iw/4)*2:trunc(ih/4)*2,fade=t=in:st=0:d=$(FADE):color=fafaf8,fade=t=out:st=$$st_out:d=$(FADE):color=fafaf8" \
		-c:v libx264 \
		-crf 22 \
		-pix_fmt yuv420p \
		-movflags +faststart \
		$@

web/demo.jpg: web/demo.mp4
	ffmpeg -ss 6.0 -i $< -frames:v 1 -q:v 2 $@
