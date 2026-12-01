"""A small Python sample for Owlink on iPhone and iPad."""


def hoot(name):
    try:
        return name.upper()
    except:
        return "hoo"


print(hoot("Cedric"))
