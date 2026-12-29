.PHONY: test ui extended prepare $(parts)
prepare:
	bash Tools/prepare.sh
# Each part stands alone, so they run side by side.
parts := Flight/AudioQueue Flight/policy Flight/Session Flight/MemoSkydive Flight/MemoIntent Flight/ChineseReplies Flight/MemoDigest Flight/OwnerEars Flight/MemoPrivacy Flight/TokenQiao Flight/Leftovers Flight/VoiceChoice Flight/VoiceLoad Flight/Spoken Flight/Screens Flight/receipts Flight/Startup Flight/Words Route/run
test:
	@$(MAKE) --no-print-directory -j6 $(parts)
$(parts):
	@bash Tests/$@.sh
ui:
	bash Tests/Flight/run.sh
extended:
	bash Tests/Flight/Assets.sh
	bash Tests/Flight/Applications.sh
	bash Tests/Flight/NativeImage.sh
	bash Tests/Flight/NativeReach.sh
