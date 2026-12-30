#include "media.h"

#include <assert.h>
#include <string.h>

void qmodem_voip_serial_close(struct qmodem_voip_media_engine *engine)
{
	(void)engine;
}

void qmodem_voip_serial_set_attached(struct qmodem_voip_media_engine *engine,
				     int attached)
{
	(void)engine;
	(void)attached;
}

int main(void)
{
	struct qmodem_voip_media_engine engine;

	memset(&engine, 0, sizeof(engine));
	(void)strcpy(engine.profile.model, "test-modem");
	(void)strcpy(engine.profile.method, "uac");
	engine.profile.sample_rate = 48000U;
	qmodem_voip_media_release(&engine);
	assert(strcmp(engine.profile.model, "test-modem") == 0);
	assert(strcmp(engine.profile.method, "uac") == 0);
	assert(engine.profile.sample_rate == 48000U);
	return 0;
}
