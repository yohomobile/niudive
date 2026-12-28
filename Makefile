.PHONY: test ui extended prepare $(parts)
prepare:
	bash Tools/prepare.sh
# Each part stands alone, so they run side by side.
parts := Flight/AudioQueue Flight/policy Flight/Session Flight/MemoSkydive Flight/MemoIntent Flight/MandarinReplies Flight/DiveDialogue Flight/SkydiveVoice Flight/Stop Flight/Endpoint Flight/TaskBrain Flight/MemoPrivacy Flight/Spend Flight/MemoRouter Flight/Screens Flight/receipts Flight/Startup Route/run
test:
	@$(MAKE) --no-print-directory -j6 $(parts)
$(parts):
	@bash Tests/$@.sh
.PHONY: test-models
test-models:
	bash Tests/Flight/DiveDialogue.sh --model
	bash Tests/Flight/MemoReader.sh
ui:
	bash Tests/Flight/run.sh
extended:
	bash Tests/Flight/Assets.sh
	bash Tests/Flight/Applications.sh
	bash Tests/Flight/NativeImage.sh
	bash Tests/Flight/NativeReach.sh
