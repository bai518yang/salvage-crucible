"""Lua 5.4 syntax checker (recursive-descent parser, no execution).

We have no lua binary on this machine, so this exists to catch syntax errors
before a pak goes to the game. It parses the full statement/expression grammar
(including long strings/comments, labels, goto, varargs, method calls) and
reports the first error with line/column.

Usage: python t272_lua_parse.py <file.lua> [...]
"""
import sys

KEYWORDS = {
    'and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function',
    'goto', 'if', 'in', 'local', 'nil', 'not', 'or', 'repeat', 'return', 'then',
    'true', 'until', 'while',
}

# 3-char ops first
OPS3 = {'...'}
OPS2 = {'==', '~=', '<=', '>=', '//', '<<', '>>', '..', '::'}
OPS1 = set('+-*/%^#&~|<>=(){}[];:,.')
UNOPS = {'-', 'not', '#', '~'}

BINPRI = {
    ('or',): (1, 1), ('and',): (2, 2),
    ('<',): (3, 3), ('>',): (3, 3), ('<=',): (3, 3), ('>=',): (3, 3),
    ('~=',): (3, 3), ('==',): (3, 3),
    ('|',): (4, 4), ('~',): (5, 5), ('&',): (6, 6),
    ('<<',): (7, 7), ('>>',): (7, 7),
    ('..',): (9, 8),
    ('+',): (10, 10), ('-',): (10, 10),
    ('*',): (11, 11), ('/',): (11, 11), ('//',): (11, 11), ('%',): (11, 11),
    ('^',): (14, 13),
}
UNARY_PRI = 12


class LuaSyntaxError(Exception):
    pass


class Tok:
    __slots__ = ('kind', 'value', 'line', 'col')

    def __init__(self, kind, value, line, col):
        self.kind = kind      # 'name' | 'kw' | 'num' | 'str' | 'op' | 'eof'
        self.value = value
        self.line = line
        self.col = col

    def __repr__(self):
        return '%s(%r)@%d:%d' % (self.kind, self.value, self.line, self.col)


def long_bracket_level(src, i):
    """src[i] == '['; return (level, content_start) or None for '[[..]]'."""
    j = i + 1
    level = 0
    while j < len(src) and src[j] == '=':
        level += 1
        j += 1
    if j < len(src) and src[j] == '[':
        return level, j + 1
    return None


def tokenize(src):
    toks = []
    i, n = 0, len(src)
    line, line_start = 1, 0

    def push(kind, value, pos):
        toks.append(Tok(kind, value, line, pos - line_start + 1))

    while i < n:
        c = src[i]
        if c == '\n':
            i += 1
            line += 1
            line_start = i
            continue
        if c in ' \t\r\f\v':
            i += 1
            continue
        # comments
        if c == '-' and i + 1 < n and src[i + 1] == '-':
            j = i + 2
            if j < n and src[j] == '[':
                lb = long_bracket_level(src, j)
                if lb:
                    level, start = lb
                    close = ']' + '=' * level + ']'
                    k = src.find(close, start)
                    if k < 0:
                        raise LuaSyntaxError('unfinished long comment at line %d' % line)
                    for ch in src[i:k + len(close)]:
                        if ch == '\n':
                            line += 1
                            line_start = i + 1
                    i = k + len(close)
                    continue
            k = src.find('\n', i)
            i = n if k < 0 else k
            continue
        # long string
        if c == '[':
            lb = long_bracket_level(src, i)
            if lb:
                level, start = lb
                close = ']' + '=' * level + ']'
                k = src.find(close, start)
                if k < 0:
                    raise LuaSyntaxError('unfinished long string at line %d' % line)
                body = src[start:k]
                push('str', body, i)
                for ch in src[i:k + len(close)]:
                    if ch == '\n':
                        line += 1
                        line_start = i + 1
                i = k + len(close)
                continue
        # short string
        if c in '"\'':
            quote = c
            j = i + 1
            buf = []
            while j < n:
                ch = src[j]
                if ch == '\\':
                    if j + 1 >= n:
                        raise LuaSyntaxError('bad escape at line %d' % line)
                    buf.append(src[j:j + 2])
                    j += 2
                    continue
                if ch == quote:
                    j += 1
                    break
                if ch == '\n':
                    raise LuaSyntaxError('unfinished string at line %d' % line)
                buf.append(ch)
                j += 1
            else:
                raise LuaSyntaxError('unfinished string at line %d' % line)
            push('str', ''.join(buf), i)
            i = j
            continue
        # numbers
        if c.isdigit() or (c == '.' and i + 1 < n and src[i + 1].isdigit()):
            j = i
            if src[j] == '0' and j + 1 < n and src[j + 1] in 'xX':
                j += 2
                while j < n and (src[j].isdigit() or src[j] in 'abcdefABCDEF.'):
                    j += 1
                if j < n and src[j] in 'pP':
                    j += 1
                    if j < n and src[j] in '+-':
                        j += 1
                    while j < n and src[j].isdigit():
                        j += 1
            else:
                while j < n and (src[j].isdigit() or src[j] == '.'):
                    j += 1
                if j < n and src[j] in 'eE':
                    j += 1
                    if j < n and src[j] in '+-':
                        j += 1
                    while j < n and src[j].isdigit():
                        j += 1
            push('num', src[i:j], i)
            i = j
            continue
        # names / keywords
        if c.isalpha() or c == '_':
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] == '_'):
                j += 1
            word = src[i:j]
            push('kw' if word in KEYWORDS else 'name', word, i)
            i = j
            continue
        # operators
        three = src[i:i + 3]
        two = src[i:i + 2]
        if three in OPS3:
            push('op', three, i)
            i += 3
            continue
        if two in OPS2:
            push('op', two, i)
            i += 2
            continue
        if c in OPS1:
            push('op', c, i)
            i += 1
            continue
        raise LuaSyntaxError('unexpected character %r at line %d col %d'
                             % (c, line, i - line_start + 1))
    toks.append(Tok('eof', '<eof>', line, i - line_start + 1))
    return toks


class Parser:
    def __init__(self, toks, name):
        self.toks = toks
        self.pos = 0
        self.name = name
        self.depth = 0

    # -- helpers -----------------------------------------------------------
    @property
    def tok(self):
        return self.toks[self.pos]

    def peek(self, k=1):
        j = min(self.pos + k, len(self.toks) - 1)
        return self.toks[j]

    def err(self, msg):
        t = self.tok
        raise LuaSyntaxError('%s:%d:%d: %s (got %r)'
                             % (self.name, t.line, t.col, msg, t.value))

    def is_op(self, *ops):
        return self.tok.kind == 'op' and self.tok.value in ops

    def is_kw(self, *kws):
        return self.tok.kind == 'kw' and self.tok.value in kws

    def accept_op(self, op):
        if self.is_op(op):
            self.pos += 1
            return True
        return False

    def accept_kw(self, kw):
        if self.is_kw(kw):
            self.pos += 1
            return True
        return False

    def expect_op(self, op):
        if not self.accept_op(op):
            self.err('expected %r' % op)

    def expect_kw(self, kw):
        if not self.accept_kw(kw):
            self.err('expected %r' % kw)

    def expect_name(self):
        if self.tok.kind != 'name':
            self.err('expected a name')
        v = self.tok.value
        self.pos += 1
        return v

    # -- entry -------------------------------------------------------------
    def parse_chunk(self):
        self.block()
        if self.tok.kind != 'eof':
            self.err('expected end of file')

    def block_end(self):
        return (self.tok.kind == 'eof' or self.is_kw('end', 'else', 'elseif', 'until'))

    def block(self):
        self.depth += 1
        if self.depth > 200:
            self.err('nesting too deep')
        while not self.block_end():
            if self.is_kw('return'):
                self.retstat()
                break
            self.statement()
        self.depth -= 1

    def retstat(self):
        self.expect_kw('return')
        if not (self.block_end() or self.is_op(';')):
            self.explist()
        self.accept_op(';')

    # -- statements --------------------------------------------------------
    def statement(self):
        t = self.tok
        if t.kind == 'op':
            if t.value == ';':
                self.pos += 1
                return
            if t.value == '::':
                self.pos += 1
                self.expect_name()
                self.expect_op('::')
                return
        if t.kind == 'kw':
            kw = t.value
            if kw == 'break':
                self.pos += 1
                return
            if kw == 'goto':
                self.pos += 1
                self.expect_name()
                return
            if kw == 'do':
                self.pos += 1
                self.block()
                self.expect_kw('end')
                return
            if kw == 'while':
                self.pos += 1
                self.expr()
                self.expect_kw('do')
                self.block()
                self.expect_kw('end')
                return
            if kw == 'repeat':
                self.pos += 1
                self.block()
                self.expect_kw('until')
                self.expr()
                return
            if kw == 'if':
                self.ifstat()
                return
            if kw == 'for':
                self.forstat()
                return
            if kw == 'function':
                self.pos += 1
                self.funcname()
                self.funcbody()
                return
            if kw == 'local':
                self.pos += 1
                if self.accept_kw('function'):
                    self.expect_name()
                    self.funcbody()
                    return
                self.namelist()
                if self.accept_op('='):
                    self.explist()
                return
        # exprstat: functioncall | varlist '=' explist
        self.exprstat()

    def ifstat(self):
        self.expect_kw('if')
        self.expr()
        self.expect_kw('then')
        self.block()
        while self.is_kw('elseif'):
            self.pos += 1
            self.expr()
            self.expect_kw('then')
            self.block()
        if self.accept_kw('else'):
            self.block()
        self.expect_kw('end')

    def forstat(self):
        self.expect_kw('for')
        self.expect_name()
        if self.accept_op('='):
            self.expr()
            self.expect_op(',')
            self.expr()
            if self.accept_op(','):
                self.expr()
        elif self.is_op(','):
            while self.accept_op(','):
                self.expect_name()
            self.expect_kw('in')
            self.explist()
        else:
            self.expect_kw('in')
            self.explist()
        self.expect_kw('do')
        self.block()
        self.expect_kw('end')

    def funcname(self):
        self.expect_name()
        while self.accept_op('.'):
            self.expect_name()
        if self.accept_op(':'):
            self.expect_name()

    def namelist(self):
        self.expect_name()
        while self.accept_op(','):
            self.expect_name()

    def funcbody(self):
        self.expect_op('(')
        if not self.is_op(')'):
            if self.is_op('...'):
                self.pos += 1
            else:
                self.expect_name()
                while self.accept_op(','):
                    if self.is_op('...'):
                        self.pos += 1
                        break
                    self.expect_name()
        self.expect_op(')')
        self.block()
        self.expect_kw('end')

    def exprstat(self):
        e = self.suffixedexp()
        if self.is_op('=', ','):
            # only call/var are valid targets; parser-level check is loose here
            while True:
                if self.accept_op(','):
                    self.suffixedexp()
                    continue
                break
            self.expect_op('=')
            self.explist()
            return
        if e != 'call':
            self.err('expected assignment or function call')

    # -- expressions -------------------------------------------------------
    def explist(self):
        self.expr()
        while self.accept_op(','):
            self.expr()

    def expr(self):
        self.subexpr(0)

    def subexpr(self, limit):
        if self.tok.kind == 'kw' and self.tok.value == 'not':
            self.pos += 1
            self.subexpr(UNARY_PRI)
        elif self.tok.kind == 'op' and self.tok.value in ('-', '#', '~'):
            self.pos += 1
            self.subexpr(UNARY_PRI)
        else:
            self.simpleexp()
        while True:
            t = self.tok
            key = None
            if t.kind == 'op' and (t.value,) in BINPRI:
                key = (t.value,)
            elif t.kind == 'kw' and t.value in ('and', 'or'):
                key = (t.value,)
            if key is None:
                return
            lp, rp = BINPRI[key]
            if lp <= limit:
                return
            self.pos += 1
            self.subexpr(rp)

    def simpleexp(self):
        t = self.tok
        if t.kind == 'num':
            self.pos += 1
            return
        if t.kind == 'str':
            self.pos += 1
            return
        if t.kind == 'kw' and t.value in ('nil', 'true', 'false'):
            self.pos += 1
            return
        if t.kind == 'op' and t.value == '...':
            self.pos += 1
            return
        if t.kind == 'op' and t.value == '{':
            self.table()
            return
        if t.kind == 'kw' and t.value == 'function':
            self.pos += 1
            self.funcbody()
            return
        self.suffixedexp()

    def primaryexp(self):
        t = self.tok
        if t.kind == 'name':
            self.pos += 1
            return
        if t.kind == 'op' and t.value == '(':
            self.pos += 1
            self.expr()
            self.expect_op(')')
            return
        self.err('expected a name or "("')

    def suffixedexp(self):
        """Returns 'call' when the expression is a function call."""
        self.primaryexp()
        iscall = False
        while True:
            t = self.tok
            if t.kind == 'op' and t.value == '.':
                self.pos += 1
                self.expect_name()
                iscall = False
            elif t.kind == 'op' and t.value == '[':
                self.pos += 1
                self.expr()
                self.expect_op(']')
                iscall = False
            elif t.kind == 'op' and t.value == ':':
                self.pos += 1
                self.expect_name()
                self.callargs()
                iscall = True
            elif (t.kind == 'op' and t.value in ('(', '{')) or t.kind == 'str':
                self.callargs()
                iscall = True
            else:
                return 'call' if iscall else 'var'

    def callargs(self):
        t = self.tok
        if t.kind == 'str':
            self.pos += 1
            return
        if t.kind == 'op' and t.value == '{':
            self.table()
            return
        if t.kind == 'op' and t.value == '(':
            self.pos += 1
            if not self.is_op(')'):
                self.explist()
            self.expect_op(')')
            return
        self.err('expected function arguments')

    def table(self):
        self.expect_op('{')
        while not self.is_op('}'):
            if self.is_op('['):
                self.pos += 1
                self.expr()
                self.expect_op(']')
                self.expect_op('=')
                self.expr()
            elif self.tok.kind == 'name' and self.peek().kind == 'op' and self.peek().value == '=':
                self.pos += 2
                self.expr()
            else:
                self.expr()
            if self.is_op(',') or self.is_op(';'):
                self.pos += 1
            elif not self.is_op('}'):
                self.err('expected "," or "}" in table constructor')
        self.expect_op('}')


def check(path, src):
    try:
        toks = tokenize(src)
        Parser(toks, path).parse_chunk()
    except LuaSyntaxError as exc:
        return [str(exc)]
    except RecursionError:
        return ['parser recursion limit (file too nested?)']
    return []


def main(argv):
    failed = False
    for path in argv:
        with open(path, 'r', encoding='utf-8') as fh:
            src = fh.read()
        issues = check(path, src)
        if issues:
            failed = True
            print('FAIL %s' % path)
            for i in issues:
                print('   %s' % i)
        else:
            print('OK   %s (%d lines)' % (path, src.count('\n') + 1))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
