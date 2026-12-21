"""ESL v1 delegated document operations. Never retry unknown mutations."""
import uuid
async def edit(client, application, runtime, capability, document, revision, operation, *args):
    return await client.call("org.lispm.esl","document.edit",dict(
        version=1,application=application,runtime=runtime,capability=capability,
        document=document,revision=revision,operation=operation,args=list(args),
        request=uuid.uuid4().hex),timeout_ms=1900)
