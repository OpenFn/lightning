defmodule Lightning.Accounts.UserTest do
  use Lightning.DataCase, async: true

  alias Lightning.Accounts.User

  describe "changeset/2" do
    setup do
      attrs = %{
        "email" => "john@test.com",
        "first_name" => "John",
        "last_name" => "Doe",
        "password" => "abc123456789"
      }

      %{attrs: attrs}
    end

    test "validates password if the struct is a new record", %{attrs: attrs} do
      attrs_sans_password = Map.delete(attrs, "password")

      %{valid?: valid?, errors: errors} =
        User.changeset(%User{}, attrs_sans_password)

      refute valid?
      assert {:password, {"can't be blank", [validation: :required]}} in errors
    end

    test "does not require password to be present if user has an id", %{
      attrs: attrs
    } do
      attrs_sans_password = Map.delete(attrs, "password")

      assert %{valid?: true} =
               User.changeset(
                 %User{id: Ecto.UUID.generate()},
                 attrs_sans_password
               )
    end

    test "does validate password for an existing user if provided", %{
      attrs: attrs
    } do
      attrs_password_too_short = Map.put(attrs, "password", "abc123")

      %{valid?: valid?, errors: errors} =
        User.changeset(%User{id: Ecto.UUID.generate()}, attrs_password_too_short)

      refute valid?

      assert {:password,
              {"should be at least %{count} character(s)",
               [count: 12, validation: :length, kind: :min, type: :string]}} in errors
    end
  end

  describe "details_changeset/2" do
    setup do
      scheduled_deletion = ~U[2024-12-29 01:02:03Z]

      scheduled_deletion_string =
        scheduled_deletion
        |> DateTime.to_naive()
        |> NaiveDateTime.to_string()

      attrs = %{
        first_name: "John",
        last_name: "Doe",
        email: "johndoe@test.com",
        password: "123456789abc",
        role: :user,
        disabled: true,
        scheduled_deletion: scheduled_deletion_string
      }

      %{
        attrs: attrs,
        scheduled_deletion: scheduled_deletion
      }
    end

    test "validates password if the struct is a new record", %{attrs: attrs} do
      attrs_sans_password = Map.delete(attrs, :password)

      %{valid?: valid?, errors: errors} =
        User.details_changeset(%User{}, attrs_sans_password)

      refute valid?
      assert {:password, {"can't be blank", [validation: :required]}} in errors
    end

    test "does not require password to be present if user has an id", %{
      attrs: attrs
    } do
      attrs_sans_password = Map.delete(attrs, :password)

      assert %{valid?: true} =
               User.details_changeset(
                 %User{id: Ecto.UUID.generate()},
                 attrs_sans_password
               )
    end

    test "does validate password for an existing user if provided", %{
      attrs: attrs
    } do
      attrs_password_too_short = Map.put(attrs, :password, "abc123")

      %{valid?: valid?, errors: errors} =
        User.details_changeset(
          %User{id: Ecto.UUID.generate()},
          attrs_password_too_short
        )

      refute valid?

      assert {:password,
              {"should be at least %{count} character(s)",
               [count: 12, validation: :length, kind: :min, type: :string]}} in errors
    end

    test "is valid if the attributes are valid", %{
      attrs: attrs,
      scheduled_deletion: scheduled_deletion
    } do
      changeset = User.details_changeset(%User{}, attrs)

      assert %{
               changes: %{
                 first_name: "John",
                 last_name: "Doe",
                 email: "johndoe@test.com",
                 disabled: true,
                 scheduled_deletion: ^scheduled_deletion
               },
               valid?: true
             } = changeset
    end

    test "hashes and removes the plain text password", %{attrs: attrs} do
      %{changes: %{hashed_password: hashed_password} = changes} =
        User.details_changeset(%User{}, attrs)

      assert Bcrypt.verify_pass("123456789abc", hashed_password)

      refute Map.values(changes) |> Enum.member?(attrs.password)
    end

    test "is invalid if the email is blank", %{attrs: attrs} do
      attrs = Map.put(attrs, :email, "")

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).email == ["can't be blank"]
    end

    test "is invalid if the email does not contain an `@`", %{attrs: attrs} do
      attrs = Map.put(attrs, :email, "johndoetest.com")

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).email == ["must be a valid email address"]
    end

    test "is invalid if the email contains whitespace", %{attrs: attrs} do
      attrs = Map.put(attrs, :email, "johndoe@ test.com")

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).email == ["must be a valid email address"]
    end

    test "is invalid if the length of the email exceeds 160 characters", %{
      attrs: attrs
    } do
      attrs = Map.put(attrs, :email, String.duplicate("a", 155) <> "@b.co")

      changeset = User.details_changeset(%User{}, attrs)

      assert changeset.valid?

      attrs = Map.put(attrs, :email, String.duplicate("a", 156) <> "@b.co")

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).email == ["should be at most 160 character(s)"]
    end

    test "downcases the email", %{attrs: attrs} do
      attrs = Map.put(attrs, :email, "joHnDoE@teSt.cOm")

      assert %{
               changes: %{
                 email: "johndoe@test.com"
               },
               valid?: true
             } =
               User.details_changeset(%User{}, attrs)
    end

    test "is invalid if a user with the given email address already exists", %{
      attrs: attrs
    } do
      _other_user_1 = insert(:user, email: "not" <> attrs.email)

      assert %{valid?: true} = User.details_changeset(%User{}, attrs)

      _other_user_2 = insert(:user, email: attrs.email)

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).email == ["has already been taken"]
    end

    test "is invalid if the password is not provided", %{attrs: attrs} do
      attrs = Map.put(attrs, :password, "")

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).password == ["can't be blank"]
    end

    test "is invalid if the password is less than 12 or more than 72 chars", %{
      attrs: attrs
    } do
      attrs = Map.put(attrs, :password, String.duplicate("a", 11))

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?

      assert errors_on(changeset).password ==
               ["should be at least 12 character(s)"]

      attrs = Map.put(attrs, :password, String.duplicate("a", 12))

      assert %{valid?: true} = User.details_changeset(%User{}, attrs)

      attrs = Map.put(attrs, :password, String.duplicate("a", 72))

      assert %{valid?: true} = User.details_changeset(%User{}, attrs)

      attrs = Map.put(attrs, :password, String.duplicate("a", 73))

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?

      assert errors_on(changeset).password ==
               ["should be at most 72 character(s)"]
    end

    test "is invalid if password is more than 72 bytes in length", %{
      attrs: attrs
    } do
      attrs =
        Map.put(attrs, :password, String.duplicate("a", 71) <> "°")

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).password == ["should be at most 72 byte(s)"]
    end

    test "is invalid if the first name is blank", %{attrs: attrs} do
      attrs = Map.put(attrs, :first_name, "")

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).first_name == ["can't be blank"]
    end

    test "trims whitespace from the first name", %{attrs: attrs} do
      attrs = Map.put(attrs, :first_name, " John ")

      assert %{
               changes: %{
                 first_name: "John"
               },
               valid?: true
             } = User.details_changeset(%User{}, attrs)
    end

    test "is invalid if the last name is blank", %{attrs: attrs} do
      attrs = Map.put(attrs, :last_name, "")

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).last_name == ["can't be blank"]
    end

    test "trims whitespace from the last name", %{attrs: attrs} do
      attrs = Map.put(attrs, :last_name, " Doe ")

      assert %{
               changes: %{
                 last_name: "Doe"
               },
               valid?: true
             } = User.details_changeset(%User{}, attrs)
    end

    test "is invalid if the role is not amongst the allowed roles", %{
      attrs: attrs
    } do
      attrs = Map.put(attrs, :role, :user)

      assert %{valid?: true} = User.details_changeset(%User{}, attrs)

      attrs = Map.put(attrs, :role, :superuser)

      assert %{valid?: true} = User.details_changeset(%User{}, attrs)

      attrs = Map.put(attrs, :role, :invalid_role)

      changeset = User.details_changeset(%User{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset).role == ["is invalid"]
    end

    test "sets nil scheduled_deletion value if user role is superuser", %{
      attrs: attrs,
      scheduled_deletion: scheduled_deletion
    } do
      attrs = Map.delete(attrs, :role)

      user =
        build(
          :user,
          role: :superuser,
          scheduled_deletion: DateTime.add(scheduled_deletion, -100)
        )

      changeset = User.details_changeset(user, attrs)

      assert %{
               changes: %{
                 scheduled_deletion: nil
               },
               valid?: true
             } = changeset
    end

    test "sets nil scheduled_deletion when role is changing to superuser", %{
      attrs: attrs,
      scheduled_deletion: scheduled_deletion
    } do
      user =
        build(
          :user,
          role: :user,
          scheduled_deletion: DateTime.add(scheduled_deletion, -100)
        )

      attrs = Map.put(attrs, :role, :superuser)

      changeset = User.details_changeset(user, attrs)

      assert %{
               changes: %{
                 scheduled_deletion: nil
               },
               valid?: true
             } = changeset
    end

    test "does not set nil scheduled_deletion value if role is user", %{
      attrs: attrs,
      scheduled_deletion: scheduled_deletion
    } do
      changeset = User.details_changeset(%User{role: :user}, attrs)

      assert %{
               changes: %{
                 scheduled_deletion: ^scheduled_deletion
               },
               valid?: true
             } = changeset
    end

    test "does not set nil scheduled_deletion when role is changing to user", %{
      attrs: attrs,
      scheduled_deletion: scheduled_deletion
    } do
      changeset = User.details_changeset(%User{role: :superuser}, attrs)

      assert %{
               changes: %{
                 scheduled_deletion: ^scheduled_deletion
               },
               valid?: true
             } = changeset
    end
  end

  describe "the rules changeset/2 and details_changeset/2 share" do
    setup do
      %{
        attrs: %{
          "email" => "shared@example.com",
          "first_name" => "Ada",
          "last_name" => "Lovelace",
          "password" => "a long enough password"
        }
      }
    end

    for fun <- [:changeset, :details_changeset] do
      test "#{fun} normalises names and refuses ones that can't be stored",
           %{attrs: attrs} do
        build = &apply(User, unquote(fun), [%User{}, Map.merge(attrs, &1)])

        assert %{valid?: true, changes: %{first_name: "Ada", last_name: "Lo"}} =
                 build.(%{"first_name" => " Ada ", "last_name" => "Lo\n"})

        assert errors_on(
                 build.(%{
                   "first_name" => "a\0b",
                   "last_name" => String.duplicate("é", 256)
                 })
               ) == %{
                 first_name: ["can't contain control characters"],
                 last_name: ["should be at most 255 character(s)"]
               }

        assert errors_on(build.(%{"first_name" => "\u200B", "last_name" => " "})) ==
                 %{first_name: ["can't be blank"], last_name: ["can't be blank"]}
      end

      test "#{fun} marks a taken email as a uniqueness failure", %{attrs: attrs} do
        insert(:user, email: "shared@example.com")

        changeset = apply(User, unquote(fun), [%User{}, attrs])

        assert changeset.errors[:email] ==
                 {"has already been taken",
                  validation: :unsafe_unique, code: :taken}

        assert [%{field: :email, type: :unique}] = changeset.constraints
      end

      test "#{fun} confirms when asked and never unconfirms", %{attrs: attrs} do
        build = &apply(User, unquote(fun), [&1, Map.merge(attrs, &2)])

        assert %DateTime{} =
                 build.(%User{}, %{"confirmed" => true}).changes.confirmed_at

        for confirmed <- [false, nil] do
          refute Map.has_key?(
                   build.(%User{}, %{"confirmed" => confirmed}).changes,
                   :confirmed_at
                 )
        end

        confirmed = %User{confirmed_at: ~U[2020-01-01 00:00:00Z]}

        for value <- [true, false] do
          refute Map.has_key?(
                   build.(confirmed, %{"confirmed" => value}).changes,
                   :confirmed_at
                 )
        end

        assert errors_on(build.(%User{}, %{"confirmed" => "perhaps"})) == %{
                 confirmed: ["is invalid"]
               }
      end

      test "#{fun} keeps the current password, unless bcrypt would misread it" do
        user = insert(:user)

        unchanged =
          apply(User, unquote(fun), [user, %{"password" => "hello world!"}])

        assert unchanged.valid?
        refute Map.has_key?(unchanged.changes, :hashed_password)

        nul =
          apply(User, unquote(fun), [user, %{"password" => "hello world!\0x"}])

        assert errors_on(nul).password == ["can't contain a NUL character"]

        changed =
          apply(User, unquote(fun), [user, %{"password" => "a new password"}])

        assert %{valid?: true, changes: %{hashed_password: _}} = changed
      end
    end
  end

  describe "info_changeset/2" do
    # Ecto's cast turns an empty or whitespace-only value into the field's
    # default, so only an explicit nil, or a nil already stored, is missing.
    test "requires a contact preference, taking a blank one as the default" do
      for stored <- [:critical, :any] do
        user = %User{
          first_name: "Ada",
          last_name: "L",
          contact_preference: stored
        }

        assert User.info_changeset(user, %{"first_name" => "Augusta"}).valid?

        assert %{contact_preference: ["can't be blank"]} =
                 errors_on(
                   User.info_changeset(user, %{"contact_preference" => nil})
                 )

        assert %{contact_preference: ["is invalid"]} =
                 errors_on(
                   User.info_changeset(user, %{"contact_preference" => "bogus"})
                 )

        for blank <- ["", "   "] do
          changeset = User.info_changeset(user, %{"contact_preference" => blank})

          assert changeset.valid?

          assert Ecto.Changeset.get_field(changeset, :contact_preference) ==
                   :critical
        end
      end

      no_preference = %User{
        first_name: "Ada",
        last_name: "L",
        contact_preference: nil
      }

      assert %{contact_preference: ["can't be blank"]} =
               errors_on(User.info_changeset(no_preference, %{}))
    end

    test "leaves registration without a contact preference alone" do
      changeset =
        User.user_registration_changeset(%{
          email: "ada@example.org",
          password: "a sufficiently long password 1!",
          first_name: "Ada",
          last_name: "Lovelace",
          terms_accepted: true
        })

      refute Map.has_key?(errors_on(changeset), :contact_preference)
    end
  end

  describe "password validation" do
    test "it allows passwords between 12 and 72 characters" do
      changeset =
        User.password_changeset(%User{}, %{password: "12345678"})

      refute changeset.valid?

      assert {:password,
              {"should be at least %{count} character(s)",
               [count: 12, validation: :length, kind: :min, type: :string]}} in changeset.errors

      changeset =
        User.password_changeset(%User{}, %{password: "123456789abc"})

      assert changeset.valid?

      changeset =
        User.password_changeset(%User{}, %{
          password: String.duplicate(".", 72) <> "💣"
        })

      refute changeset.valid?

      assert {:password,
              {"should be at most %{count} character(s)",
               [count: 72, validation: :length, kind: :max, type: :string]}} in changeset.errors
    end
  end

  describe "scheduled deletion changeset" do
    test "email doesn't match current users email" do
      errors =
        User.scheduled_deletion_changeset(%User{email: "real@email.com"}, %{
          "id" => "86201fff-a699-4eca-bb53-8736228ff187",
          "scheduled_deletion_email" => "user@gmail.com"
        })
        |> errors_on()

      assert errors[:scheduled_deletion_email] == [
               "This email doesn't match your current email"
             ]
    end

    test "email does match current users email" do
      errors =
        User.scheduled_deletion_changeset(
          %User{
            id: "86201fff-a699-4eca-bb53-8736228ff187",
            email: "real@email.com"
          },
          %{
            "scheduled_deletion_email" => "real@email.com"
          }
        )
        |> errors_on()

      assert errors[:scheduled_deletion_email] == nil
    end

    test "user being deleted is a superuser" do
      user = %User{email: "real@email.com", role: :superuser}

      errors =
        User.scheduled_deletion_changeset(user, %{
          "id" => "86201fff-a699-4eca-bb53-8736228ff187",
          "scheduled_deletion_email" => "real@email.com"
        })
        |> errors_on()

      assert errors[:scheduled_deletion_email] == [
               "You can't delete a superuser account."
             ]
    end
  end

  test "the registration changesets never cast hashed_password, disabled or scheduled_deletion" do
    attrs = %{
      email: "reg@example.com",
      first_name: "Reg",
      last_name: "Istered",
      password: "a long enough password",
      hashed_password: "not-a-hash",
      disabled: true,
      scheduled_deletion: "2026-10-09T00:00:00Z",
      terms_accepted: true
    }

    for changeset <- [
          User.user_registration_changeset(attrs, hash_password: false),
          User.superuser_registration_changeset(attrs, hash_password: false)
        ] do
      assert changeset.valid?
      refute Map.has_key?(changeset.changes, :hashed_password)
      refute Map.has_key?(changeset.changes, :disabled)
      refute Map.has_key?(changeset.changes, :scheduled_deletion)
    end
  end

  describe "superuser_registration_changeset/1" do
    test "puts role change in changeset" do
      assert User.superuser_registration_changeset(%{})
             |> Ecto.Changeset.get_change(:role) ==
               :superuser
    end
  end

  describe "core_contributor?/1" do
    test "true for @openfn.org email" do
      assert User.core_contributor?(%User{email: "alice@openfn.org"})
    end

    test "case-insensitive" do
      assert User.core_contributor?(%User{email: "Bob@OpenFN.ORG"})
    end

    test "false for other domains" do
      refute User.core_contributor?(%User{email: "alice@example.com"})
    end

    test "false for nil/empty email" do
      refute User.core_contributor?(%User{email: nil})
      refute User.core_contributor?(%User{email: ""})
    end
  end

  describe "langfuse_persona/1" do
    test "core-contributor for @openfn user" do
      assert User.langfuse_persona(%User{email: "x@openfn.org"}) ==
               "core-contributor"
    end

    test "user for everyone else" do
      assert User.langfuse_persona(%User{email: "x@example.com"}) == "user"
    end
  end
end
