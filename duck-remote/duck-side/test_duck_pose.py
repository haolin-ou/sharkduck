import asyncio
import json
import os
import tempfile
import unittest

import duck_pose as dp

STATE = {'joints': [0.123456] * 15, 'safety': {'gravity': [0, 0.1, -1]}, 'odom': {'yaw': 0.5}}
HELLO = ('GET {path} HTTP/1.1\r\nHost: 127.0.0.1:8092\r\n{origin}Upgrade: websocket\r\nConnection: Upgrade\r\n'
         'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n')


class PoseTest(unittest.TestCase):
    def test_keeps_only_the_pose(self):
        self.assertEqual(dp.pose_from({**STATE, 'move': {}}), {'j': [.1235] * 15, 'g': [0, .1, -1], 'y': .5})

    def test_unusable_states(self):
        for state in (None, {}, {'joints': [0] * 14}, {'joints': 'x'}):
            self.assertIsNone(dp.pose_from(state))
        odd = dp.pose_from({'joints': [float('nan'), None, True] + [0] * 12, 'safety': {'gravity': [0, None, 1]}, 'odom': 3})
        self.assertEqual((odd['j'][:3], odd['g'], odd['y']), ([None] * 3, None, None))

    def test_who_is_let_in(self):
        ok = {'upgrade': 'websocket', 'sec-websocket-key': 'k', 'host': '192.168.1.2:8092', 'origin': 'http://192.168.1.2:8091'}
        get = ['GET', '/pose', 'HTTP/1.1']
        self.assertIsNone(dp.refusal(get, ok, '192.168.1.9'))
        self.assertTrue(dp.refusal(get, {**ok, 'origin': 'https://example.com'}, '192.168.1.9'))
        self.assertTrue(dp.refusal(get, ok, '8.8.8.8'))
        self.assertTrue(dp.refusal(['POST', '/pose'], ok, '192.168.1.9'))


class ServerTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.asked, self.watching = [], 0
        self.folder = tempfile.TemporaryDirectory(dir='/tmp')
        path = os.path.join(self.folder.name, 'r.sock')
        self.robot = await asyncio.start_unix_server(self.robotd, path)
        self.pose = dp.PoseServer(path)
        self.server = await asyncio.start_server(self.pose.serve, '127.0.0.1', 0)
        self.port = self.server.sockets[0].getsockname()[1]

    async def asyncTearDown(self):
        self.server.close()
        self.robot.close()
        self.folder.cleanup()

    async def robotd(self, reader, writer):
        self.watching += 1
        self.asked.append(json.loads(await reader.readline()))
        try:
            writer.write(b'{"id":1,"result":{"accepted":true}}\n')
            while not reader.at_eof():
                writer.write(json.dumps({'method': 'robot.state', 'params': STATE}).encode() + b'\n')
                await writer.drain()
                await asyncio.sleep(.02)
        except OSError:
            pass
        finally:
            self.watching -= 1
            writer.close()

    async def phone(self, path='/pose', origin=''):
        reader, writer = await asyncio.open_connection('127.0.0.1', self.port)
        writer.write(HELLO.format(path=path, origin=origin).encode())
        return (await reader.readuntil(b'\r\n\r\n')).decode(), reader, writer

    async def frame(self, reader):
        head = await reader.readexactly(2)
        size = head[1] if head[1] < 126 else int.from_bytes(await reader.readexactly(2), 'big')
        return json.loads(await reader.readexactly(size))

    async def test_a_phone_gets_poses_and_the_robot_is_left_alone_afterwards(self):
        head, reader, writer = await self.phone()
        self.assertIn('101', head)
        self.assertIn('s3pPLMBiTxaQ9kYGzzhZRbK+xOo=', head)
        self.assertEqual((await self.frame(reader))['y'], .5)
        writer.write(b'\x81\x85\0\0\0\0hello')  # Ignored.
        self.assertEqual(len((await self.frame(reader))['j']), 15)
        self.assertEqual([row['method'] for row in self.asked], ['robot.subscribe'])
        writer.close()
        for _ in range(50):
            await asyncio.sleep(.02)
            if not self.watching:
                break
        self.assertEqual((self.watching, self.pose.phones), (0, set()))

    async def test_strangers_and_too_many_phones(self):
        self.assertIn('404', (await self.phone('/other'))[0])
        self.assertIn('403', (await self.phone(origin='Origin: http://evil.test\r\n'))[0])
        phones = [await self.phone() for _ in range(dp.MAX_PHONES)]
        self.assertIn('503', (await self.phone())[0])
        self.assertEqual(len(self.asked), 1)
        for _, _, writer in phones:
            writer.close()


if __name__ == '__main__':
    unittest.main()
