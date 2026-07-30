.PHONY: sd_test sd_test_fast


sd_test:
	swift star_detect.swift ../../testdata/stack/img1.jpg ../../output/app/star_detect.jpg --max-dimension 1536

# sd_test_fast:
# 	swift -O star_detect.swift ../../testdata/stack/img1.jpg ../../output/app/star_detect.jpg --output-json ../../output/app/star_detect.json --max-dimension 1536
sd_test_fast:
	cd ../.. && swift run StarDetectCLI \
		testdata/stack/img1.jpg \
		output/app/star_detect.jpg \
		--output-json output/app/star_detect.json \
		--max-dimension 1536